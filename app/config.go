package main

import (
	"log/slog"
	"os"
)

type Config struct {
	Port     string
	LogLevel string
	Env      string
	Version  string
}

func getenv(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}

func loadConfig() Config {
	return Config{
		Port:     getenv("PORT", "8080"),
		LogLevel: getenv("LOG_LEVEL", "info"),
		Env:      getenv("ENVIRONMENT", "local"),
		Version:  getenv("APP_VERSION", version),
	}
}

func (c Config) slogLevel() slog.Level {
	var l slog.Level
	if err := l.UnmarshalText([]byte(c.LogLevel)); err != nil {
		return slog.LevelInfo
	}
	return l
}
