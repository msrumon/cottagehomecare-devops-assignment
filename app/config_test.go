package main

import (
	"log/slog"
	"testing"
)

func TestLoadConfigDefaults(t *testing.T) {
	for _, k := range []string{"PORT", "LOG_LEVEL", "ENVIRONMENT", "APP_VERSION"} {
		t.Setenv(k, "")
	}
	cfg := loadConfig()
	if cfg.Port != "8080" || cfg.LogLevel != "info" || cfg.Env != "local" || cfg.Version != version {
		t.Fatalf("unexpected defaults: %+v", cfg)
	}
}

func TestLoadConfigFromEnv(t *testing.T) {
	t.Setenv("PORT", "9090")
	t.Setenv("LOG_LEVEL", "debug")
	t.Setenv("ENVIRONMENT", "staging")
	t.Setenv("APP_VERSION", "2.0.0")
	cfg := loadConfig()
	if cfg.Port != "9090" || cfg.LogLevel != "debug" || cfg.Env != "staging" || cfg.Version != "2.0.0" {
		t.Fatalf("unexpected config: %+v", cfg)
	}
}

func TestSlogLevel(t *testing.T) {
	cases := map[string]slog.Level{
		"debug":   slog.LevelDebug,
		"warn":    slog.LevelWarn,
		"error":   slog.LevelError,
		"garbage": slog.LevelInfo,
	}
	for in, want := range cases {
		if got := (Config{LogLevel: in}).slogLevel(); got != want {
			t.Errorf("slogLevel(%q) = %v, want %v", in, got, want)
		}
	}
}
