# Assignment :: DevOps :: Cottage Home Care

A small Go web service, taken from source to a containerized, observable deployment.
Contents: app, Docker image, CI/CD, Terraform (AWS), Kubernetes, observability stack, health script.

> **Reading guide.** The default branch of this repository is `master`. Wherever the task says `main`, read `master`.

**Tested on:** Docker Desktop (Docker 29.10.1, overlay2) on WSL2 Ubuntu, Go 1.27, Terraform 1.17.3, AWS region `ap-southeast-1`.

## Contents

1. [Architecture](#architecture)
2. [Repository layout](#repository-layout)
3. [Prerequisites](#prerequisites)
4. [Getting started](#getting-started)
5. [Running the tests](#running-the-tests)
6. [Configuration](#configuration)
7. [Image](#image)
8. [Health script](#health-script)
9. [CI/CD](#cicd)
10. [Terraform (AWS)](#terraform-aws)
11. [Kubernetes](#kubernetes)
12. [Observability](#observability)
13. [Troubleshooting](#troubleshooting)
14. [Explaining design choices](#explaining-design-choices)
15. [Deployment and rollback strategy](#deployment-and-rollback-strategy)
16. [Security considerations](#security-considerations)
17. [Monthly AWS cost estimate](#monthly-aws-cost-estimate)
18. [Rooms for improvements](#rooms-for-improvements)
19. [Using AI](#using-ai)

## Architecture

**Delivery path (CI/CD to AWS):**

```mermaid
flowchart LR
    dev([Developer]) -->|pull request| pr[GitHub Actions<br/>PR checks]
    dev -->|merge to master| cd[GitHub Actions<br/>build and deploy]
    cd -->|OIDC, no stored keys| role[IAM deploy role]
    cd -->|push amd64 + arm64| ecr[(ECR<br/>immutable tags)]
    cd -->|SSM SendCommand<br/>deploy-app TAG| ec2

    subgraph vpc [AWS VPC, one public subnet]
        ec2[EC2 instance<br/>Docker + app container<br/>port 8080 only]
    end

    ec2 -->|pull image| ecr
    ec2 -->|awslogs driver| cw[(CloudWatch Logs<br/>retention set)]
    user([User]) -->|HTTP 8080| ec2
```

**Local observability stack (`compose.mon.yaml`):**

```mermaid
flowchart LR
    subgraph mon [monitoring network, internal: no host or internet access]
        prom[Prometheus<br/>7d retention]
        loki[Loki<br/>7d retention]
        alloy[Alloy]
        ne[Node Exporter]
        cad[cAdvisor]
    end
    app[app :8080] -->|/metrics| prom
    ne --> prom
    cad --> prom
    sock[(Docker socket)] --> alloy -->|JSON logs| loki
    graf[Grafana :3000<br/>frontend network] --> prom
    graf --> loki
    you([You]) -->|only exposed UI| graf
```

## Repository layout

```text
app/                    Go service, tests
Dockerfile              multi-stage build onto scratch
compose.yaml            app (healthcheck, restart policy, resource limits)
compose.mon.yaml        observability stack (override file)
monitoring/             Prometheus, Loki, Alloy, Grafana provisioning and dashboards
scripts/                system_health.sh and its systemd service and timer
terraform/bootstrap/    one-time: state bucket, GitHub OIDC provider, ECR repository
terraform/              per-environment stack (EC2, VPC, IAM, logs); environments/*.tfvars
k8s/                    Kubernetes manifests
.github/workflows/      pr.yaml (pull requests), master.yaml (build and deploy)
```

## Prerequisites

- Docker Desktop / Docker Engine with Compose v2 and Buildkit
- Git
- curl
- Terraform 1.10 or newer (S3 native state locking), and the AWS CLI, only for the AWS part
- `shellcheck`, optional, to lint the health script

## Getting started

```bash
git clone https://github.com/msrumon/cottagehomecare-devops-assignment.git
cd cottagehomecare-devops-assignment
cp .env.example .env
```

### 1. Running the app only

```bash
docker compose up --build --detach
docker compose ps
curl localhost:8080
curl localhost:8080/health
curl localhost:8080/metrics | grep http_
```

Stop it with `docker compose down`.

### 2. Running the app with observability stack

```bash
docker compose --file compose.yaml --file compose.mon.yaml up --build --detach
docker compose --file compose.yaml --file compose.mon.yaml ps
```

Generate some traffic, including errors, so the dashboards have data:

```bash
for i in $(seq 1 50); do curl -s localhost:8080/ >/dev/null; done
for i in $(seq 1 10); do curl -s localhost:8080/error >/dev/null; done
```

> `/error` returns HTTP 500 on purpose. It exists to demonstrate alerts and is disabled when `ENVIRONMENT=production`.

### 3. Seeing in Grafana

1. Go to <http://localhost:3000>.
2. Log in with `GRAFANA_ADMIN_USER` / `GRAFANA_ADMIN_PASSWORD` from your `.env` (defaults to: `admin` / `admin`).
3. Open **Dashboards -> DevOps Tasks**. Three dashboards are provisioned from files: **Application**, **Host**, and **Containers**.
4. For raw queries, use **Explore** with the **Prometheus** or **Loki** data source, e.g. `{service="app", level="error"}`.

> Data sources and dashboards come from [`monitoring/grafana/`](./monitoring/grafana/), not from manual UI setup.

### 4. Stopping and cleaning up

```bash
docker compose --file compose.yaml --file compose.mon.yaml down
docker compose --file compose.yaml --file compose.mon.yaml down --volumes
```

## Running the tests

```bash
cd app
go test -race -cover ./...
```

Coverage is about 82%. The uncovered code is process wiring (`main` and `run`: signal setup and `net.Listen`), which is exercised in practice by the Docker, smoke-test and Kubernetes steps. The graceful-shutdown logic (`serve`) is tested directly.

For a per-function breakdown:

```bash
go test -coverprofile=coverage.out ./...
go tool cover -func=coverage.out
```

## Configuration

The app reads everything from environment variables:

| Variable      | Default          | Meaning                                                         |
| ------------- | ---------------- | --------------------------------------------------------------- |
| `PORT`        | `8080`           | Listen port                                                     |
| `LOG_LEVEL`   | `info`           | `debug`, `info`, `warn` or `error`                              |
| `ENVIRONMENT` | `local`          | Environment name; `/error` is disabled when set to `production` |
| `APP_VERSION` | build-time value | Version shown on `/`; the AWS deploy sets it to the image tag   |

Grafana credentials come from `.env` (`GRAFANA_ADMIN_USER`, `GRAFANA_ADMIN_PASSWORD`). `.env` is git-ignored; only `.env.example` is committed.

## Image

Final image size: **9.9 MB** (multi-stage build, static Go binary on `scratch`, runs as UID 10001).

## Health script

[`scripts/system_health.sh`](./scripts/system_health.sh) reports CPU, memory, disk usage for every real filesystem, load average, and the top 5 processes by memory.

```bash
./scripts/system_health.sh --help
./scripts/system_health.sh                       # human-readable, appends to health_log.txt
./scripts/system_health.sh --json                # one JSON object per run
./scripts/system_health.sh --cpu 70 --mem 75 --disk 85 --crit-margin 10
echo $?                                          # 0 OK, 1 warning, 2 critical, 3 usage/runtime error
```

- **Thresholds:** `--cpu`, `--mem`, `--disk` set the warning level. Critical is the warning level plus `--crit-margin` (capped at 100).
- **Output:** breaches print `[WARNING]` or `[CRITICAL]` lines. With `--json` or `--quiet`, alerts go to stderr so stdout stays machine-readable.
- **Log rotation:** the log rotates by size (`--max-kb`) and keeps `--keep` old files.
- **Safety:** `set -euo pipefail`; `df` runs under `timeout` so a hung network mount can't hang the script; read-only mounts (snap, ISO) are skipped so they don't raise false alarms. ShellCheck is clean.
- **Scheduling (every 5 minutes) with systemd:**

```bash
sudo cp scripts/system_health.sh /usr/local/bin/
sudo cp scripts/systemd/system-health.{service,timer} /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now system-health.timer
systemctl list-timers system-health.timer
```

The service uses `SuccessExitStatus=1` so a warning does not mark the unit as failed, and `LogsDirectory=system_health` for a writable log location. A plain cron alternative is `*/5 * * * * /usr/local/bin/system_health.sh --quiet`.

## CI/CD

### On every pull request (`.github/workflows/pr.yaml`)

| Job      | What it checks                                                                                           |
| -------- | -------------------------------------------------------------------------------------------------------- |
| `app`    | `gofmt`, `go vet`, tests with the race detector, coverage gate at 75% (the coverage report is uploaded)  |
| `lint`   | hadolint on the Dockerfile, shellcheck on the scripts                                                    |
| `config` | `docker compose config`, `promtool` on the Prometheus config and rules, JSON validity of the dashboards  |
| `image`  | builds the image, Trivy scan (the build **fails on CRITICAL**), then a container smoke test of `/health` |

### On push to `master` (`.github/workflows/master.yaml`)

1. `test`: unit tests again, so a direct push can't skip them.
2. `build`: assumes the AWS role through GitHub OIDC, then builds **linux/amd64 and linux/arm64** with buildx and the GitHub Actions cache, and pushes to ECR. Tags: `<sha7>` and `<VERSION>-<sha7>` (for example `0.1.0-ab12cd3`; `VERSION` is a file in the repo root). If the SHA tag already exists the push is skipped, because ECR tags are immutable.
3. `deploy`: runs `deploy-app <sha7>` on the instance through **SSM**, then a separate smoke test checks `/health` and which image tag is running. `deploy-app` rolls back by itself (see [Deployment and rollback](#deployment-and-rollback-strategy)).

### Secrets and variables

There are **no long-lived AWS secrets**. Access uses GitHub OIDC, so the repository needs only non-sensitive **variables** (Settings -> Secrets and variables -> Actions -> **Variables**, at repository level):

| Variable              | Value                                                                    |
| --------------------- | ------------------------------------------------------------------------ |
| `AWS_REGION`          | `ap-southeast-1`                                                         |
| `ECR_REPOSITORY`      | `chc-devops-app`                                                         |
| `AWS_DEPLOY_ROLE_ARN` | `terraform output deploy_role_arn` (changes when the stack is recreated) |
| `AWS_INSTANCE_ID`     | `terraform output instance_id` (changes when the stack is recreated)     |
| `APP_URL` (optional)  | `terraform output app_url`, enables an extra external smoke test         |

The deploy job deliberately has no `environment:` key. It would change the OIDC subject from `ref:refs/heads/master` to `environment:<name>`, which the staging role does not trust.

### Supply-chain note

In March 2026 the `aquasecurity/trivy-action` tags were force-pushed to malicious code. I do not use that action. The PR workflow downloads a pinned Trivy release (v0.69.3, a version confirmed safe) and verifies its SHA-256 checksum before running it. The other actions are pinned by major-version tag; pinning them to commit SHAs is on the improvement list.

## Terraform (AWS)

Two stacks:

| Stack                 | Purpose                                                                                                                           | State              |
| --------------------- | --------------------------------------------------------------------------------------------------------------------------------- | ------------------ |
| `terraform/bootstrap` | S3 state bucket (versioned, encrypted, TLS-only), GitHub OIDC provider, ECR repo (immutable tags, scan on push, lifecycle policy) | local, run once    |
| `terraform/`          | VPC, security group, instance role and profile, CloudWatch log group, EC2 instance, GitHub deploy role                            | S3, native locking |

Why two stacks: the state bucket cannot store the state of the stack that creates it, and the OIDC provider and ECR repository are shared by every environment, so they exist once.

### Prerequisites

An IAM user (not the root account) with permissions to manage these resources, credentials stored with `aws configure`, and `aws sts get-caller-identity` working.

### Run

```bash
# one time
cd terraform/bootstrap
terraform init && terraform apply

# staging
cd ..
terraform init -backend-config=environments/backend-staging.hcl
terraform plan  -var-file=environments/staging.tfvars -out=staging.tfplan
terraform apply staging.tfplan
terraform output

# when switching environments
terraform init -reconfigure -backend-config=environments/backend-production.hcl
terraform plan -var-file=environments/production.tfvars
```

Staging and production differ in variables only: VPC range, log retention, log level, and the OIDC subject allowed to deploy (staging: the `master` branch, may push images; production: a GitHub Environment named `production`, may not push images).

### What the instance gets

- No SSH, no port 22. Inbound is only the app port; outbound is HTTPS only. Shell access and deployments go through SSM.
- IMDSv2 required, encrypted gp3 root volume.
- Instance role: SSM core, pull from this one ECR repository, write to this one log group.
- User data installs Docker and writes `/usr/local/bin/deploy-app`.
- Logs go to CloudWatch Logs `/chc-devops/<environment>/app` through Docker's `awslogs` driver, with explicit retention.

### Destroy

```bash
terraform destroy -var-file=environments/staging.tfvars
# only when completely finished, from terraform/bootstrap:
terraform destroy
```

The bucket and ECR repository have `force_destroy`/`force_delete` enabled so the assessment can be cleaned up completely. Do not do this in a real account.

## Observability

Stack: Prometheus, Grafana, Loki, Alloy, Node Exporter, cAdvisor. Run it with the commands in [Getting started](#getting-started).

### Dashboards

| Dashboard       | Shows                                                                                      |
| --------------- | ------------------------------------------------------------------------------------------ |
| **Application** | request rate, error ratio, latency percentiles, plus a Loki panel with the app's log lines |
| **Host**        | CPU, memory, disk, load from Node Exporter                                                 |
| **Containers**  | per-container CPU and memory from cAdvisor                                                 |

### Alerts and why these thresholds

Prometheus scrapes every 15 s and evaluates rules every 15 s. `for:` is how long a condition must hold before an alert fires, so each one is a trade between speed and noise.

| Alert                      | Condition                                           | `for` | Reasoning                                                                                                                                |
| -------------------------- | --------------------------------------------------- | ----- | ---------------------------------------------------------------------------------------------------------------------------------------- |
| `AppDown` (critical)       | `up{job="app"} == 0`                                | 1m    | Four missed scrapes. Survives a container restart or one slow scrape, still pages quickly when the service is really gone.               |
| `HighErrorRate`            | 5xx ratio > 5% over 5m, **and** traffic > 0.1 req/s | 5m    | A ratio alone fires on one failed request on an idle service, so a minimum traffic guard is part of the rule. 5m avoids short blips.     |
| `HostDiskUsageHigh`        | any real filesystem > 80% used                      | 10m   | Disks fill slowly, and 80% leaves time to act. 10m ignores transient spikes such as image pulls. Pseudo filesystems are excluded.        |
| `ContainerMemoryNearLimit` | working set > 90% of the container's memory limit   | 5m    | The app has a 128 MiB limit, and above about 100% the kernel OOM-kills it. Needs a limit to be set, so unlimited containers are skipped. |
| `HighLatencyP95`           | p95 request duration > 500 ms                       | 10m   | The service does almost no work, so half a second means saturation. Latency is noisy, hence the longer window.                           |

### Error-spike walkthrough

1. Start the stack and open **Dashboards -> DevOps Tasks -> Application**.
2. Generate mixed traffic with a steady error share for about 7 minutes:

   ```bash
   for i in $(seq 1 840); do
     curl -s localhost:8080/ >/dev/null
     curl -s localhost:8080/error >/dev/null
     sleep 0.5
   done
   ```

3. Within a minute the **error ratio** panel jumps to about 50% and the **Loki** panel fills with `level=error` lines.
4. In Grafana go to **Alerting -> Alert rules**. `HighErrorRate` shows **Pending** at once and turns **Firing** after 5 minutes. That gap is the `for:` duration doing its job.
5. Drill down in **Explore -> Loki**: `{service="app", level="error"}` to see the failing lines, then `{service="app"} | path="/error"` to filter by the structured-metadata field.
6. Stop the loop. The ratio falls and the alert resolves.

### Known limitation: cAdvisor on Docker Desktop / WSL2

On my machine (Docker Desktop on WSL2) cAdvisor only reported systemd cgroup IDs and no per-container `name` label, so the **Containers** dashboard and the `ContainerMemoryNearLimit` alert showed no data. This is a known limitation of how Docker Desktop exposes cgroups. The queries and mounts are the standard ones, and I expect the dashboard to work on native Linux or on an EC2 host, but **I did not verify that**.

## Troubleshooting

| Symptom                                                 | Cause and fix                                                                                                                    |
| ------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------- |
| `GRAFANA_ADMIN_PASSWORD` error on `up`                  | `.env` is missing or empty. Run `cp .env.example .env`.                                                                          |
| `path / is mounted on / but it is not a shared mount`   | The Node Exporter mount is plain `/:/host:ro` (no `rslave`) for this reason. Don't add it back on setups where `/` isn't shared. |
| cAdvisor image pull fails or "manifest not found"       | cAdvisor 0.53+ is published only to `ghcr.io/google/cadvisor`, not `gcr.io`.                                                     |
| Alloy: permission denied on `/var/run/docker.sock`      | Add `user: root` to the `alloy` service (see Security Considerations).                                                           |
| Host dashboard shows unexpected values on macOS/Windows | Docker Desktop runs in a VM, so Node Exporter reports the VM, not your laptop. On native Linux it reports the real host.         |
| Containers dashboard empty                              | See the cAdvisor limitation above.                                                                                               |
| Dashboards empty                                        | Generate traffic (step 2) and set the time range to the last 15 minutes.                                                         |
| Terraform: `No valid credential sources found`          | No AWS credentials in this shell. Run `aws configure`, then `aws sts get-caller-identity`.                                       |
| Deploy job fails at "Configure AWS credentials"         | The repo variables are missing or stale (the role ARN and instance ID change when the stack is recreated).                       |

---

## Explaining Design Choices

### App

- **Explicit path per route** instead of reading the URL. A scanner hitting `/random123` can't create endless label values.
- **Health checks log at debug.** Kubernetes and Docker probes would otherwise drown the logs, and it keeps the Loki volume down.
- **Errors logged at `error` level** with `level`, `path`, and `status` fields. Alloy turns `level` into a label.
- **`/error` is disabled when `ENVIRONMENT=production`.** It exists so you can demo the alerts and the error-spike walkthrough.
- **`--healthcheck` flag** exists because the final image is `scratch`: no shell and no curl to run a health check with.
- **Server timeouts** are set because Go's defaults have none, which is a slow-client risk.

### Docker

- **`scratch` instead of distroless.** The binary is static (`CGO_ENABLED=0`) and needs nothing else, so the image is 9.9 MB with nothing to patch. The trade-off is no shell and no CA bundle, so it can't make outbound TLS calls and is harder to debug. Distroless would fix both for a few more MB; if the service starts calling external APIs, that is the first change I would make.
- **`--platform=$BUILDPLATFORM` plus `GOARCH=$TARGETARCH`:** Go cross-compiles natively, so the arm64 build in CI doesn't run under slow QEMU emulation. That's a real build-time win for the multi-arch requirement.
- **Cache mounts** keep Go's module and build caches between builds.
- **Exec-form `HEALTHCHECK`** calls the binary itself.
- **Pinning:** base images use exact version tags (never `latest`). Digests are stronger because a tag can move; that is on the improvement list.
- **Hardening at run time:** read-only root filesystem, all capabilities dropped, `no-new-privileges`, memory and CPU limits, UID 10001.

### Prometheus

- **`internal: true` network:** Prometheus, Loki, Alloy, Node Exporter, and cAdvisor can talk to each other but not to the host or internet. Grafana sits on a second `frontend` network, because internal networks can't publish ports. That satisfies "only Grafana is exposed" structurally, not just by omission.
- **The app also joins** `monitoring` so Prometheus can scrape it. Its own `8080:8080` publish from the base compose is separate and is the app, not the stack.
- **Retention:** 7 days by time, with a 2 GB size cap as a safety net so a busy host can't fill the disk.
- **Node Exporter:** `pid: host` and a read-only `/:/host:ro` mount let it see real host processes and filesystems, and `--path.rootfs=/host` tells it where they are. The container isn't privileged. I dropped `rslave` because it fails on setups where `/` isn't a shared mount (Docker Desktop/WSL2).
- **cAdvisor:** it needs read-only access to `/`, `/sys`, and `/var/lib/docker` to read cgroup and filesystem stats per container, plus `/dev/kmsg`. I avoided `privileged: true`. If cAdvisor fails to start on your machine, the fallback is `privileged: true`, which is a real trade-off: it grants the container nearly full host access.
- **Alloy and the Docker socket:** the socket mount is needed for Docker service discovery. It is effectively root-equivalent on the host even read-only, which I list under Security Considerations.
- **Grafana password** uses `${VAR:?message}`, so compose refuses to start if it's unset, which beats a silent default.

### Loki

- **Labels:** `service`, `container`, `level`. A Loki label creates a separate stream, so cardinality is multiplied. These three together produce a few dozen streams at most, and `container` matches cAdvisor's `name` label so you can pivot between metrics and logs.
- **`path`, `method`, and `status` are structured metadata, not labels.** They're still filterable (`{service="app"} | path="/error"`) without creating streams. Even though the routes are a fixed set, `status` and `path` combine into many streams, and the habit is worth keeping. Never use request IDs, user IDs, or raw URLs as labels.
- **`level` is a label** because "show me only errors" is the most common first filter, and it has just four values.
- **Parsing is limited to `service="app"`** because Prometheus, Loki, and Grafana write logfmt, not JSON.
- **Retention is 7 days** in both Loki and Prometheus, so metrics and logs cover the same window.

### AWS and CI/CD

- **ECR instead of GHCR.** The instance authenticates with its IAM role, so it needs no registry password at all, and image pushes use the same OIDC role as the deploy. GHCR would need a token stored on the instance or in GitHub. ECR costs a little storage; I judged removing a stored credential worth that.
- **SSM instead of SSH.** No inbound port 22, no key pair to lose, and every command is recorded in AWS. The deploy role can only run the stock shell document on one instance.
- **Bootstrap split** (see [Terraform](#terraform-aws)): the state bucket cannot manage itself.
- **One public subnet, no NAT gateway.** A single instance needs no private tier, and a NAT gateway alone would cost more than everything else here.
- **Immutable image tags.** A tag always means the same image, which makes rollback exact. The cost is that re-running a build for the same commit must skip the push, which the workflow handles.
- **Instance replaced when the deploy script changes** (`user_data_replace_on_change`). Simple and fine for a demo; a real fleet would roll out new scripts through SSM instead.
- **Default branch `master`** was kept deliberately; the workflows and the OIDC subject use it.

## Deployment and Rollback Strategy

**Deployment.** Each merge to `master` produces an image tagged with the short commit SHA. The `deploy` job calls `deploy-app <sha>` on the instance through SSM. The script:

1. validates the tag and logs in to ECR with the instance role;
2. **pulls the new image first**. If the pull fails, the running container is untouched and the deploy fails;
3. replaces the container and polls `/health` for up to 40 seconds;
4. on success records the tag in `/var/lib/app/current_tag`.

**Rollback.** If the new container is not healthy in time, the script removes it, prints its last logs, and starts the **previous tag** recorded in `current_tag`, then exits non-zero. The CI job turns red and shows the output, so a failed release is visible even though service was restored automatically. The first-ever deploy has no previous tag, so it just fails.

**Manual rollback.** Because tags are immutable and every build stays in ECR (the lifecycle policy keeps the latest 20), any earlier release can be redeployed exactly:

```bash
aws ssm send-command --instance-ids <id> --document-name AWS-RunShellScript \
  --parameters 'commands=["/usr/local/bin/deploy-app <old-sha>"]'
```

**Production** uses the same image and the same script, but its role cannot push images and only a GitHub Environment named `production` (which can require manual approval) can assume it. That means production only ever runs an image that already passed through staging.

## Security Considerations

- **No secrets in the repository.** `.env` is git-ignored; CI uses OIDC with short-lived credentials instead of stored AWS keys.
- **Least privilege.** The instance role can pull from one repository and write to one log group. The deploy role can run one SSM document on one instance, and only staging can push images. The OIDC trust uses `StringEquals` on the exact repository and branch, not a wildcard.
- **Network.** Inbound is only the app port; no SSH; outbound is HTTPS only; IMDSv2 is required with a hop limit of 1 so containers cannot reach the instance credentials.
- **Container.** Non-root user, `scratch` base (no shell or package manager to abuse), read-only root filesystem, all capabilities dropped, `no-new-privileges`, resource limits.
- **Supply chain.** Trivy fails PRs on CRITICAL findings and ECR scans on push. I replaced the compromised Trivy action with a checksum-verified pinned binary (see [CI/CD](#supply-chain-note)).
- **State.** The S3 state bucket is versioned, encrypted, blocks public access, and denies non-TLS requests.
- **Monitoring mounts.** The Docker socket given to Alloy is effectively root on the host. Node Exporter and cAdvisor mount host paths read-only, but they still expose host details to anyone who can reach them, which is why they sit on an `internal` network and only Grafana is published. In production I would put a socket proxy in front of Alloy or ship logs through the logging driver instead.
- **Known gaps.** The app port is open to `0.0.0.0/0` over plain HTTP (see below). Actions are pinned by tag, not by commit SHA.
- **Credentials hygiene.** A dedicated IAM user is used for Terraform, never the root account. Its access key is deleted when the assessment is over.

## Monthly AWS cost estimate

For one environment running 24/7 (730 hours) in `ap-southeast-1`, at list prices and without the free tier:

| Item                       | Estimate          | Notes                                                       |
| -------------------------- | ----------------- | ----------------------------------------------------------- |
| EC2 `t3.micro`             | about $9.64       | $0.0132/hour                                                |
| Public IPv4 address        | about $3.65       | $0.005/hour; AWS charges for every public IPv4 address      |
| EBS gp3 root volume, 8 GB  | under $1          | about $0.10 per GB-month                                    |
| CloudWatch Logs            | under $1          | ingestion is about $0.50/GB; this service logs very little  |
| ECR, S3 state, OIDC, IAM   | under $0.10       | a ~10 MB image and a few KB of state                        |
| NAT gateway                | **$0 (not used)** | would add roughly $40 or more per month; avoided on purpose |
| **Total, one environment** | **about $14-15**  | staging plus production would be about $29                  |

The EC2 hourly price was checked against a public price list; the other figures are rounded AWS list prices and should be treated as estimates. Data transfer is excluded (a low-traffic service stays within the free allowance). For this assessment the real cost is a few cents, because the stack is destroyed after the evidence is captured.

## Rooms for Improvements

- **TLS and a stable address:** put an ALB or CloudFront with an ACM certificate in front, and restrict the app security group to it. Today it is HTTP on an instance IP that changes on every rebuild.
- **High availability:** an Auto Scaling group across two subnets behind the load balancer. A single instance is a single point of failure.
- **Pin actions and images by digest** (commit SHAs for Actions, `@sha256:` for base images) and keep Dependabot updating them.
- **Release process:** semantic-release or tag-driven releases instead of a hand-edited `VERSION` file; image signing with cosign and an SBOM.
- **Rollout strategy:** blue/green or canary instead of replacing one container; today there is a few seconds of downtime per deploy.
- **Alerting delivery:** the alerts only show in Prometheus and Grafana. Add Alertmanager with Slack or email routing and runbook links.
- **Logs and metrics in AWS:** ship the metrics stack to the cloud environment too (this one is local); add CloudWatch alarms for the instance.
- **Terraform:** split reusable modules, add `tflint` and `terraform validate` to the PR workflow, and a plan comment on PRs.
- **Verify the Containers dashboard** on native Linux and capture its screenshot.
- **Replace the instance with a managed option** (ECS Fargate or EKS) once there is more than one service.

## Using AI

I used Claude (Anthropic) throughout this assignment as a guide and pair programmer: to plan the order of work, draft code and configuration (the Go service, Dockerfile, compose files, monitoring configuration, shell script, GitHub workflows and Terraform), and to explain concepts while I worked.

How I used it responsibly:

- I ran, tested and reviewed everything myself. Where output was wrong, I reported the actual error back rather than trusting the draft.
- Several suggestions turned out to be wrong or unsafe and were corrected during the work: a Trivy action tag that no longer resolved and was part of a known supply-chain compromise (replaced with a checksum-verified binary), a `gcr.io` image that does not have the version I needed (moved to `ghcr.io`), a `df` parsing approach that broke on device names with spaces, and a branch-name assumption (`main` vs `master`) in the workflows.
- Terraform could not be run by the assistant, so I validated and planned it myself and applied it against my own AWS account.
- The design decisions and trade-offs in this document are ones I reviewed and can defend.
