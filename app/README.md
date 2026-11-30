# checkout (demo service)

Minimal Go service that the platform builds, scans, publishes and deploys.

| Endpoint | Purpose |
|---|---|
| `GET /healthz` | Liveness and the CI health gate: `200 ok` while the process serves HTTP |
| `GET /readyz` | Readiness: `503` once SIGTERM is received, so the ALB drains the pod first |
| `GET /version` | `{"version","commit"}`; the CI health gate waits until it reports the promoted version |
| `POST /api/checkout` | Demo API: validates `{merchant_id, amount_cents, currency}`, returns `201` with an order id |
| `GET /metrics` | Prometheus metrics: `http_requests_total`, `http_request_duration_seconds` (SLO buckets around 300 ms) |

`FAULT_ERROR_RATE=0.5` makes half of `/api/checkout` calls return `500`; it is used to demonstrate an aborted canary.

```bash
go test -race ./...                                    # unit tests
docker build -t checkout:dev .                         # image (distroless, non-root)
docker run --rm -p 8080:8080 checkout:dev
curl -i localhost:8080/healthz
```

Not implemented (documented mocks): reading assets from S3 via the IRSA role,
Postgres access and Sentry reporting. The infrastructure for all three exists
(IRSA role, `postgres` stub and Secrets Manager entries, `SENTRY_DSN` secret).
