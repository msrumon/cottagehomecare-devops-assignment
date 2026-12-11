#!/usr/bin/env bash

set -euo pipefail

CPU_WARN=90
MEM_WARN=85
DISK_WARN=80
CRIT_MARGIN=10
LOG_FILE="health_log.txt"
MAX_KB=1024
KEEP=5
JSON=0
QUIET=0

STATUS=0
alerts=()

usage() {
  cat <<'EOF'
Usage: system_health.sh [options]

Collects CPU, memory, disk and load figures plus the top 5 processes by
memory, appends a timestamped entry to a log file and prints it.

Options:
  --cpu N          warn when CPU usage is at least N percent (default: 90)
  --mem N          warn when memory usage is at least N percent (default: 85)
  --disk N         warn when any filesystem is at least N percent (default: 80)
  --crit-margin N  critical when a value reaches threshold + N, capped at
                   100 percent (default: 10)
  --json           write the log entry as one JSON object per line
  --log-file PATH  log file to append to (default: ./health_log.txt)
  --max-kb N       rotate the log when it reaches N KB (default: 1024)
  --keep N         number of rotated logs to keep (default: 5)
  --quiet          do not print the entry to stdout (it is still logged)
  -h, --help       show this help

Alerts appear as [WARNING] or [CRITICAL] lines in the entry. With --quiet or
--json they are also printed to stderr. Read-only mounts (snap images, ISOs)
are skipped because they cannot fill up.

Exit codes: 0 healthy, 1 warning, 2 critical, 3 usage or runtime error.
EOF
}

die() {
  echo "error: $*" >&2
  exit 3
}

need_int() {
  if ! [[ $2 =~ ^[0-9]+$ ]]; then
    die "$1 needs a whole number (got '$2')"
  fi
}

need_pct() {
  need_int "$1" "$2"
  if (($2 < 1 || $2 > 100)); then
    die "$1 must be between 1 and 100 (got '$2')"
  fi
}

while (($# > 0)); do
  case $1 in
  --cpu)
    [[ $# -ge 2 ]] || die "--cpu needs a value"
    need_pct --cpu "$2"
    CPU_WARN=$2
    shift 2
    ;;
  --mem)
    [[ $# -ge 2 ]] || die "--mem needs a value"
    need_pct --mem "$2"
    MEM_WARN=$2
    shift 2
    ;;
  --disk)
    [[ $# -ge 2 ]] || die "--disk needs a value"
    need_pct --disk "$2"
    DISK_WARN=$2
    shift 2
    ;;
  --crit-margin)
    [[ $# -ge 2 ]] || die "--crit-margin needs a value"
    need_int --crit-margin "$2"
    CRIT_MARGIN=$2
    shift 2
    ;;
  --log-file)
    [[ $# -ge 2 ]] || die "--log-file needs a value"
    LOG_FILE=$2
    shift 2
    ;;
  --max-kb)
    [[ $# -ge 2 ]] || die "--max-kb needs a value"
    need_int --max-kb "$2"
    MAX_KB=$2
    shift 2
    ;;
  --keep)
    [[ $# -ge 2 ]] || die "--keep needs a value"
    need_int --keep "$2"
    KEEP=$2
    shift 2
    ;;
  --json)
    JSON=1
    shift
    ;;
  --quiet)
    QUIET=1
    shift
    ;;
  -h | --help)
    usage
    exit 0
    ;;
  *)
    usage >&2
    die "unknown option: $1"
    ;;
  esac
done

if ((MAX_KB < 1 || KEEP < 1)); then
  die "--max-kb and --keep must be at least 1"
fi

for f in /proc/stat /proc/meminfo /proc/loadavg; do
  [[ -r $f ]] || die "cannot read $f (this script needs Linux)"
done

# ---------- collection ----------

collect_cpu() {
  local u1 n1 s1 i1 w1 q1 sq1 st1 u2 n2 s2 i2 w2 q2 sq2 st2
  read -r _ u1 n1 s1 i1 w1 q1 sq1 st1 _ </proc/stat
  sleep 1
  read -r _ u2 n2 s2 i2 w2 q2 sq2 st2 _ </proc/stat
  local idle=$(((i2 + w2) - (i1 + w1)))
  local total=$(((u2 + n2 + s2 + i2 + w2 + q2 + sq2 + st2) - (u1 + n1 + s1 + i1 + w1 + q1 + sq1 + st1)))
  awk -v t="$total" -v i="$idle" 'BEGIN { if (t <= 0) print "0.0"; else printf "%.1f\n", (t - i) * 100 / t }'
}

cpu=$(collect_cpu)

mem_line=$(awk '/^MemTotal:/ { t = $2 } /^MemAvailable:/ { a = $2 }
  END { if (t > 0) printf "%.1f %d %d\n", (t - a) * 100 / t, (t - a) / 1024, t / 1024; else print "0.0 0 0" }' /proc/meminfo)
read -r mem_pct mem_used mem_total <<<"$mem_line"

read -r load1 load5 load15 _ </proc/loadavg

declare -A readonly_mount=()
while read -r _ mp _ opts _; do
  if [[ ,$opts, == *,ro,* ]]; then
    printf -v mp '%b' "$mp"
    readonly_mount[$mp]=1
  fi
done </proc/self/mounts

disk_pct=()
disk_mp=()
while IFS=$'\t' read -r pct mp; do
  if [[ -n ${readonly_mount[$mp]-} ]]; then
    continue
  fi
  disk_pct+=("$pct")
  disk_mp+=("$mp")
done < <(timeout 10 df --output=pcent,target -x tmpfs -x devtmpfs -x squashfs -x overlay -x efivarfs 2>/dev/null |
  awk 'NR > 1 { p = $1; sub(/%/, "", p); if (p !~ /^[0-9]+$/) next; m = $2; for (i = 3; i <= NF; i++) m = m " " $i; print p "\t" m }')

top_procs=()
while IFS= read -r line; do
  top_procs+=("$line")
done < <(ps -eo pid=,user=,%mem=,rss=,comm= --sort=-%mem | sed -n '1,5p')

host=$(hostname)
ts=$(date -u +%Y-%m-%dT%H:%M:%SZ)

# ---------- evaluation ----------

bump() {
  if (($1 > STATUS)); then
    STATUS=$1
  fi
}

level_for() {
  local crit=$(($2 + CRIT_MARGIN))
  if ((crit > 100)); then
    crit=100
  fi
  awk -v v="$1" -v w="$2" -v c="$crit" \
    'BEGIN { if (v >= c) print 2; else if (v >= w) print 1; else print 0 }'
}

check() {
  local level
  level=$(level_for "$2" "$3")
  case $level in
  2)
    alerts+=("[CRITICAL] $1 at $2% (warning threshold $3%)")
    bump 2
    ;;
  1)
    alerts+=("[WARNING] $1 at $2% (threshold $3%)")
    bump 1
    ;;
  *) ;;
  esac
}

check "CPU usage" "$cpu" "$CPU_WARN"
check "Memory usage" "$mem_pct" "$MEM_WARN"
for i in "${!disk_pct[@]}"; do
  check "Disk ${disk_mp[i]}" "${disk_pct[i]}" "$DISK_WARN"
done

case $STATUS in
0) status_text=OK ;;
1) status_text=WARNING ;;
*) status_text=CRITICAL ;;
esac

# ---------- rendering ----------

json_escape() {
  printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}

render_text() {
  local i line a
  printf '=== %s host=%s status=%s ===\n' "$ts" "$host" "$status_text"
  printf 'cpu_usage:    %s%%\n' "$cpu"
  printf 'memory_usage: %s%% (%s of %s MB)\n' "$mem_pct" "$mem_used" "$mem_total"
  printf 'load_average: %s %s %s\n' "$load1" "$load5" "$load15"
  printf 'disk_usage:\n'
  for i in "${!disk_pct[@]}"; do
    printf '  %-30s %s%%\n' "${disk_mp[i]}" "${disk_pct[i]}"
  done
  printf 'top_memory_processes (pid user %%mem rss_kb command):\n'
  for line in "${top_procs[@]}"; do
    printf '  %s\n' "$line"
  done
  if ((${#alerts[@]} > 0)); then
    printf 'alerts:\n'
    for a in "${alerts[@]}"; do
      printf '  %s\n' "$a"
    done
  fi
}

render_json() {
  local sep="" disks="" procs="" alert_json="" i line a pid user pmem rss cmd
  for i in "${!disk_pct[@]}"; do
    disks+="${sep}{\"mount\":\"$(json_escape "${disk_mp[i]}")\",\"percent\":${disk_pct[i]}}"
    sep=","
  done
  sep=""
  for line in "${top_procs[@]}"; do
    read -r pid user pmem rss cmd <<<"$line"
    procs+="${sep}{\"pid\":${pid},\"user\":\"$(json_escape "$user")\",\"mem_percent\":${pmem},\"rss_kb\":${rss},\"command\":\"$(json_escape "$cmd")\"}"
    sep=","
  done
  sep=""
  for a in "${alerts[@]}"; do
    alert_json+="${sep}\"$(json_escape "$a")\""
    sep=","
  done
  printf '{"timestamp":"%s","host":"%s","status":"%s","cpu_percent":%s,' \
    "$ts" "$(json_escape "$host")" "$status_text" "$cpu"
  printf '"memory":{"percent":%s,"used_mb":%s,"total_mb":%s},' \
    "$mem_pct" "$mem_used" "$mem_total"
  printf '"load_average":{"1m":%s,"5m":%s,"15m":%s},' "$load1" "$load5" "$load15"
  printf '"disks":[%s],"top_memory_processes":[%s],"alerts":[%s]}\n' \
    "$disks" "$procs" "$alert_json"
}

if ((JSON == 1)); then
  entry=$(render_json)
else
  entry=$(render_text)
fi

# ---------- logging ----------

rotate_log() {
  local size i
  if [[ ! -f $LOG_FILE ]]; then
    return 0
  fi
  size=$(stat -c %s -- "$LOG_FILE")
  if ((size < MAX_KB * 1024)); then
    return 0
  fi
  for ((i = KEEP - 1; i >= 1; i--)); do
    if [[ -f $LOG_FILE.$i ]]; then
      mv -f -- "$LOG_FILE.$i" "$LOG_FILE.$((i + 1))"
    fi
  done
  mv -f -- "$LOG_FILE" "$LOG_FILE.1"
}

rotate_log || die "could not rotate $LOG_FILE"
printf '%s\n' "$entry" >>"$LOG_FILE" || die "could not write to $LOG_FILE"

if ((QUIET == 0)); then
  printf '%s\n' "$entry"
fi
if ((QUIET == 1 || JSON == 1)); then
  for a in "${alerts[@]}"; do
    echo "$a" >&2
  done
fi

exit "$STATUS"
