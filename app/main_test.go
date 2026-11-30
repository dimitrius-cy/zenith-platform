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

func newTestServer(t *testing.T, cfg config) *httptest.Server {
	t.Helper()
	s := newServer(cfg, slog.New(slog.NewTextHandler(io.Discard, nil)))
	ts := httptest.NewServer(s.routes())
	t.Cleanup(ts.Close)
	return ts
}

func TestHealthzReturns200(t *testing.T) {
	ts := newTestServer(t, config{})

	resp, err := http.Get(ts.URL + "/healthz")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(resp.Body)

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("GET /healthz = %d, want 200", resp.StatusCode)
	}
	if strings.TrimSpace(string(body)) != "ok" {
		t.Fatalf("GET /healthz body = %q, want ok", body)
	}
	if cc := resp.Header.Get("Cache-Control"); cc != "no-store" {
		t.Fatalf("Cache-Control = %q, want no-store (the edge must never cache health)", cc)
	}
}

func TestHealthzRejectsOtherMethods(t *testing.T) {
	ts := newTestServer(t, config{})

	resp, err := http.Post(ts.URL+"/healthz", "text/plain", nil)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusMethodNotAllowed {
		t.Fatalf("POST /healthz = %d, want 405", resp.StatusCode)
	}
}

func TestReadyzFailsDuringShutdown(t *testing.T) {
	s := newServer(config{}, slog.New(slog.NewTextHandler(io.Discard, nil)))
	ts := httptest.NewServer(s.routes())
	defer ts.Close()

	for _, tc := range []struct {
		ready bool
		want  int
	}{{true, http.StatusOK}, {false, http.StatusServiceUnavailable}} {
		s.ready.Store(tc.ready)
		resp, err := http.Get(ts.URL + "/readyz")
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		if resp.StatusCode != tc.want {
			t.Fatalf("ready=%v: GET /readyz = %d, want %d", tc.ready, resp.StatusCode, tc.want)
		}
	}
}

func TestVersionReportsBuildInfo(t *testing.T) {
	version, commit = "1.2.3", "abc1234"
	t.Cleanup(func() { version, commit = "dev", "unknown" })
	ts := newTestServer(t, config{})

	resp, err := http.Get(ts.URL + "/version")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()

	var got map[string]string
	if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
		t.Fatal(err)
	}
	if got["version"] != "1.2.3" || got["commit"] != "abc1234" {
		t.Fatalf("GET /version = %v", got)
	}
}

func TestCheckout(t *testing.T) {
	ts := newTestServer(t, config{})

	cases := []struct {
		name string
		body string
		want int
	}{
		{"valid", `{"merchant_id":"m_1","amount_cents":1999,"currency":"EUR"}`, http.StatusCreated},
		{"malformed json", `{"merchant_id":`, http.StatusBadRequest},
		{"unknown field", `{"merchant_id":"m_1","amount_cents":1,"currency":"EUR","x":1}`, http.StatusBadRequest},
		{"missing merchant", `{"amount_cents":1999,"currency":"EUR"}`, http.StatusUnprocessableEntity},
		{"zero amount", `{"merchant_id":"m_1","amount_cents":0,"currency":"EUR"}`, http.StatusUnprocessableEntity},
		{"bad currency", `{"merchant_id":"m_1","amount_cents":5,"currency":"EURO"}`, http.StatusUnprocessableEntity},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			resp, err := http.Post(ts.URL+"/api/checkout", "application/json", strings.NewReader(tc.body))
			if err != nil {
				t.Fatal(err)
			}
			defer resp.Body.Close()
			if resp.StatusCode != tc.want {
				t.Fatalf("status = %d, want %d", resp.StatusCode, tc.want)
			}
			if tc.want == http.StatusCreated {
				var got map[string]any
				if err := json.NewDecoder(resp.Body).Decode(&got); err != nil {
					t.Fatal(err)
				}
				if id, _ := got["order_id"].(string); !strings.HasPrefix(id, "ord_") {
					t.Fatalf("order_id = %v, want ord_*", got["order_id"])
				}
			}
		})
	}
}

func TestFaultInjectionFailsCheckout(t *testing.T) {
	ts := newTestServer(t, config{faultErrorRate: 1})

	resp, err := http.Post(ts.URL+"/api/checkout", "application/json",
		strings.NewReader(`{"merchant_id":"m_1","amount_cents":1,"currency":"EUR"}`))
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusInternalServerError {
		t.Fatalf("status = %d, want 500 with FAULT_ERROR_RATE=1", resp.StatusCode)
	}
}

func TestMetricsExposeREDSeries(t *testing.T) {
	ts := newTestServer(t, config{})

	// One request so the per-route series exist.
	if resp, err := http.Get(ts.URL + "/version"); err == nil {
		resp.Body.Close()
	}
	resp, err := http.Get(ts.URL + "/metrics")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(resp.Body)

	for _, want := range []string{
		`http_requests_total{code="200",method="GET",route="/version"} 1`,
		`http_request_duration_seconds_bucket{method="GET",route="/version",le="0.3"}`,
		`checkout_build_info{`,
	} {
		if !strings.Contains(string(body), want) {
			t.Errorf("/metrics missing %s", want)
		}
	}
}

func TestLoadConfigRejectsBadFaultRate(t *testing.T) {
	for _, v := range []string{"-0.1", "1.5", "abc"} {
		t.Setenv("FAULT_ERROR_RATE", v)
		if _, err := loadConfig(); err == nil {
			t.Errorf("FAULT_ERROR_RATE=%q accepted, want error", v)
		}
	}
}
