package main

import (
	"context"
	"io"
	"log/slog"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"testing"
	"time"
)

func portOf(t *testing.T, rawURL string) string {
	t.Helper()
	u, err := url.Parse(rawURL)
	if err != nil {
		t.Fatal(err)
	}
	return u.Port()
}

func TestHealthcheckOK(t *testing.T) {
	ts := httptest.NewServer(newTestHandler())
	defer ts.Close()
	t.Setenv("PORT", portOf(t, ts.URL))
	if got := healthcheck(); got != 0 {
		t.Fatalf("healthcheck() = %d, want 0", got)
	}
}

func TestHealthcheckUnhealthy(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusInternalServerError)
	}))
	defer ts.Close()
	t.Setenv("PORT", portOf(t, ts.URL))
	if got := healthcheck(); got != 1 {
		t.Fatalf("healthcheck() = %d, want 1", got)
	}
}

func TestHealthcheckConnectionRefused(t *testing.T) {
	ts := httptest.NewServer(newTestHandler())
	port := portOf(t, ts.URL)
	ts.Close()
	t.Setenv("PORT", port)
	if got := healthcheck(); got != 1 {
		t.Fatalf("healthcheck() = %d, want 1", got)
	}
}

func TestServeGracefulShutdown(t *testing.T) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	cfg := Config{Port: "0", LogLevel: "info", Env: "test", Version: "test"}
	log := slog.New(slog.NewJSONHandler(io.Discard, nil))

	done := make(chan int, 1)
	go func() { done <- serve(ctx, ln, cfg, log) }()

	url := "http://" + ln.Addr().String() + "/health"
	deadline := time.Now().Add(2 * time.Second)
	for {
		resp, err := http.Get(url)
		if err == nil {
			resp.Body.Close()
			if resp.StatusCode == http.StatusOK {
				break
			}
		}
		if time.Now().After(deadline) {
			t.Fatal("server did not become healthy")
		}
		time.Sleep(20 * time.Millisecond)
	}

	cancel() // simulates SIGTERM
	select {
	case code := <-done:
		if code != 0 {
			t.Fatalf("serve() = %d, want 0", code)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("server did not shut down")
	}
}

func TestServeFailsOnClosedListener(t *testing.T) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	ln.Close()

	cfg := Config{Port: "0", LogLevel: "info", Env: "test", Version: "test"}
	log := slog.New(slog.NewJSONHandler(io.Discard, nil))
	if code := serve(context.Background(), ln, cfg, log); code != 1 {
		t.Fatalf("serve() = %d, want 1", code)
	}
}
