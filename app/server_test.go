package main

import (
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func newTestHandler() http.Handler {
	cfg := Config{Port: "8080", LogLevel: "info", Env: "test", Version: "1.2.3"}
	log := slog.New(slog.NewJSONHandler(io.Discard, nil))
	return newServer(cfg, log).routes()
}

func get(h http.Handler, path string) *httptest.ResponseRecorder {
	rr := httptest.NewRecorder()
	h.ServeHTTP(rr, httptest.NewRequest(http.MethodGet, path, nil))
	return rr
}

func TestRoot(t *testing.T) {
	rr := get(newTestHandler(), "/")
	if rr.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200", rr.Code)
	}
	var body map[string]string
	if err := json.Unmarshal(rr.Body.Bytes(), &body); err != nil {
		t.Fatal(err)
	}
	if body["message"] != "Hello from DevOps Task!" || body["status"] != "running" || body["version"] != "1.2.3" {
		t.Fatalf("unexpected body: %v", body)
	}
}

func TestHealth(t *testing.T) {
	rr := get(newTestHandler(), "/health")
	if rr.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200", rr.Code)
	}
}

func TestMetricsCountRequestsAndErrors(t *testing.T) {
	h := newTestHandler()
	get(h, "/")
	get(h, "/error")

	body := get(h, "/metrics").Body.String()
	for _, want := range []string{
		`http_requests_total{method="GET",path="/",status="200"} 1`,
		`http_request_errors_total{method="GET",path="/error"} 1`,
		`http_request_duration_seconds_bucket`,
	} {
		if !strings.Contains(body, want) {
			t.Errorf("metrics output missing %q", want)
		}
	}
}

func TestUnknownPathIs404(t *testing.T) {
	if rr := get(newTestHandler(), "/nope"); rr.Code != http.StatusNotFound {
		t.Fatalf("status = %d, want 404", rr.Code)
	}
}
