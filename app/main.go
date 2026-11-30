// Command checkout is the demo checkout service for the Zenith platform.
//
// Endpoints:
//
//	GET  /healthz       liveness: 200 while the process can serve HTTP (no dependency checks)
//	GET  /readyz        readiness: 503 once shutdown starts, so the ALB drains the pod first
//	GET  /version       build version and commit; the CI health gate polls it
//	POST /api/checkout  demo checkout API (validates the body, returns an order id)
//	GET  /metrics       Prometheus metrics (RED metrics used by the SLOs and canary analysis)
//
// FAULT_ERROR_RATE (0..1) makes /api/checkout fail that fraction of requests
// with 500. It exists to demonstrate an aborted canary and rollback; it is
// unset (0) in every committed overlay.
package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"log/slog"
	mathrand "math/rand/v2"
	"net/http"
	"os"
	"os/signal"
	"strconv"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/collectors"
	"github.com/prometheus/client_golang/prometheus/promhttp"
)

// Set at build time: -ldflags "-X main.version=... -X main.commit=...".
var (
	version = "dev"
	commit  = "unknown"
)

type config struct {
	port           string
	faultErrorRate float64
	drainDelay     time.Duration
	shutdownGrace  time.Duration
}

func loadConfig() (config, error) {
	cfg := config{
		port:          getenv("PORT", "8080"),
		drainDelay:    5 * time.Second,
		shutdownGrace: 20 * time.Second,
	}
	if v := os.Getenv("FAULT_ERROR_RATE"); v != "" {
		rate, err := strconv.ParseFloat(v, 64)
		if err != nil || rate < 0 || rate > 1 {
			return cfg, fmt.Errorf("FAULT_ERROR_RATE must be a number in [0,1], got %q", v)
		}
		cfg.faultErrorRate = rate
	}
	if v := os.Getenv("DRAIN_DELAY"); v != "" {
		d, err := time.ParseDuration(v)
		if err != nil {
			return cfg, fmt.Errorf("DRAIN_DELAY: %w", err)
		}
		cfg.drainDelay = d
	}
	return cfg, nil
}

func getenv(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}

// server holds the handlers' shared state.
type server struct {
	cfg      config
	log      *slog.Logger
	ready    atomic.Bool
	registry *prometheus.Registry
	requests *prometheus.CounterVec
	duration *prometheus.HistogramVec
}

func newServer(cfg config, log *slog.Logger) *server {
	s := &server{cfg: cfg, log: log, registry: prometheus.NewRegistry()}

	s.requests = prometheus.NewCounterVec(prometheus.CounterOpts{
		Name: "http_requests_total",
		Help: "HTTP requests by route, method and status code.",
	}, []string{"route", "method", "code"})

	// Buckets around the 300 ms SLO threshold so P95 is resolved precisely there.
	s.duration = prometheus.NewHistogramVec(prometheus.HistogramOpts{
		Name:    "http_request_duration_seconds",
		Help:    "HTTP request latency by route and method.",
		Buckets: []float64{0.005, 0.01, 0.025, 0.05, 0.1, 0.2, 0.25, 0.3, 0.4, 0.5, 1, 2.5},
	}, []string{"route", "method"})

	buildInfo := prometheus.NewGaugeVec(prometheus.GaugeOpts{
		Name: "checkout_build_info",
		Help: "Build version and commit of the running binary (value is always 1).",
	}, []string{"version", "commit"})
	buildInfo.WithLabelValues(version, commit).Set(1)

	s.registry.MustRegister(s.requests, s.duration, buildInfo,
		collectors.NewGoCollector(), collectors.NewProcessCollector(collectors.ProcessCollectorOpts{}))
	s.ready.Store(true)
	return s
}

func (s *server) routes() http.Handler {
	mux := http.NewServeMux()
	mux.Handle("GET /healthz", s.instrument("/healthz", http.HandlerFunc(s.healthz)))
	mux.Handle("GET /readyz", s.instrument("/readyz", http.HandlerFunc(s.readyz)))
	mux.Handle("GET /version", s.instrument("/version", http.HandlerFunc(s.versionHandler)))
	mux.Handle("POST /api/checkout", s.instrument("/api/checkout", http.HandlerFunc(s.checkout)))
	mux.Handle("GET /metrics", promhttp.HandlerFor(s.registry, promhttp.HandlerOpts{}))
	return mux
}

// statusRecorder captures the status code for metrics and logs.
type statusRecorder struct {
	http.ResponseWriter
	code int
}

func (r *statusRecorder) WriteHeader(code int) {
	r.code = code
	r.ResponseWriter.WriteHeader(code)
}

func (s *server) instrument(route string, next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		rec := &statusRecorder{ResponseWriter: w, code: http.StatusOK}
		next.ServeHTTP(rec, r)
		elapsed := time.Since(start)

		s.requests.WithLabelValues(route, r.Method, strconv.Itoa(rec.code)).Inc()
		s.duration.WithLabelValues(route, r.Method).Observe(elapsed.Seconds())
		if route == "/healthz" || route == "/readyz" {
			return // probes would drown the logs
		}
		s.log.Info("request",
			"method", r.Method, "route", route, "status", rec.code,
			"duration_ms", elapsed.Milliseconds(), "request_id", r.Header.Get("Cf-Ray"))
	})
}

func (s *server) healthz(w http.ResponseWriter, _ *http.Request) {
	w.Header().Set("Content-Type", "text/plain; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	_, _ = w.Write([]byte("ok\n"))
}

func (s *server) readyz(w http.ResponseWriter, _ *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	if !s.ready.Load() {
		http.Error(w, "shutting down", http.StatusServiceUnavailable)
		return
	}
	_, _ = w.Write([]byte("ready\n"))
}

func (s *server) versionHandler(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, map[string]string{"version": version, "commit": commit})
}

type checkoutRequest struct {
	MerchantID  string `json:"merchant_id"`
	AmountCents int64  `json:"amount_cents"`
	Currency    string `json:"currency"`
}

func (r checkoutRequest) validate() error {
	switch {
	case r.MerchantID == "":
		return errors.New("merchant_id is required")
	case r.AmountCents <= 0:
		return errors.New("amount_cents must be positive")
	case len(r.Currency) != 3:
		return errors.New("currency must be a 3-letter ISO 4217 code")
	}
	return nil
}

func (s *server) checkout(w http.ResponseWriter, r *http.Request) {
	if s.cfg.faultErrorRate > 0 && mathrand.Float64() < s.cfg.faultErrorRate {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "injected fault"})
		return
	}

	var req checkoutRequest
	dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, 64<<10))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&req); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid JSON body"})
		return
	}
	if err := req.validate(); err != nil {
		writeJSON(w, http.StatusUnprocessableEntity, map[string]string{"error": err.Error()})
		return
	}

	writeJSON(w, http.StatusCreated, map[string]any{
		"order_id":     newOrderID(),
		"status":       "accepted",
		"merchant_id":  req.MerchantID,
		"amount_cents": req.AmountCents,
		"currency":     req.Currency,
	})
}

func newOrderID() string {
	b := make([]byte, 8)
	_, _ = rand.Read(b)
	return "ord_" + hex.EncodeToString(b)
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

// healthcheck is the container HEALTHCHECK (distroless has no curl).
func healthcheck(port string) int {
	client := http.Client{Timeout: 2 * time.Second}
	resp, err := client.Get("http://127.0.0.1:" + port + "/healthz")
	if err != nil {
		return 1
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return 1
	}
	return 0
}

func main() {
	check := flag.Bool("healthcheck", false, "probe /healthz on localhost and exit 0/1")
	flag.Parse()

	log := slog.New(slog.NewJSONHandler(os.Stdout, nil)).With("service", "checkout", "version", version)

	cfg, err := loadConfig()
	if err != nil {
		log.Error("invalid configuration", "error", err)
		os.Exit(2)
	}
	if *check {
		os.Exit(healthcheck(cfg.port))
	}

	s := newServer(cfg, log)
	srv := &http.Server{
		Addr:              ":" + cfg.port,
		Handler:           s.routes(),
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       10 * time.Second,
		WriteTimeout:      10 * time.Second,
		IdleTimeout:       65 * time.Second, // longer than the ALB idle timeout (60 s)
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer stop()

	errCh := make(chan error, 1)
	go func() {
		log.Info("listening", "addr", srv.Addr, "commit", commit, "fault_error_rate", cfg.faultErrorRate)
		errCh <- srv.ListenAndServe()
	}()

	select {
	case err := <-errCh:
		log.Error("server failed", "error", err)
		os.Exit(1)
	case <-ctx.Done():
	}

	// Graceful shutdown: fail readiness, wait for the ALB to deregister the
	// target, then let in-flight requests finish.
	s.ready.Store(false)
	log.Info("shutdown: draining", "delay", cfg.drainDelay)
	time.Sleep(cfg.drainDelay)

	shutdownCtx, cancel := context.WithTimeout(context.Background(), cfg.shutdownGrace)
	defer cancel()
	if err := srv.Shutdown(shutdownCtx); err != nil {
		log.Error("shutdown incomplete", "error", err)
		os.Exit(1)
	}
	log.Info("shutdown complete")
}
