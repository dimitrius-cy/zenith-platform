# Observability: SLOs, dashboards, alerts

Stack: **OpenTelemetry / Prometheus metrics → VictoriaMetrics → Grafana**,
alerts through **vmalert → Alertmanager**, application errors in **Sentry**.

What is real and what is a stub:

| Piece | State | File |
|---|---|---|
| Service metrics (`http_requests_total`, `http_request_duration_seconds`, `checkout_build_info`) | **implemented**, unit-tested | `app/main.go` |
| VictoriaMetrics + Grafana + Alertmanager (victoria-metrics-k8s-stack), scrape config | **declared** (Argo CD app, wave -5); deploys with the cluster | `gitops/clusters/*/14-monitoring.yaml`, `gitops/apps/checkout/base/monitoring.yaml` |
| SLI recording rules + alert rules 1 and 2 | **declared** (VMRule) | `gitops/apps/checkout/base/monitoring.yaml` |
| Alert rule 3 (daily cost) | **declared** (VMRule) + real AWS Budgets guardrail in Terraform | `gitops/platform/config/base/cost-alert.yaml`, `modules/budget` |
| Grafana SLO dashboard | **declared** (ConfigMap loaded by the Grafana sidecar) | `gitops/apps/checkout/base/dashboards/checkout-slo.json` |
| OTel Collector (traces, OTLP) | **stub** | `observability/otel-collector.yaml` |
| CloudWatch → VictoriaMetrics (ALB, billing) via YACE | **stub** | `observability/yace-config.yaml` |
| Monthly SLO report at the ingress (Athena over ALB logs) | **stub query** | `observability/athena-slo-report.sql` |
| Sentry | **stub**: DSN secret plumbed (Secrets Manager → ExternalSecret → env), SDK not added | `gitops/apps/checkout/base/externalsecret.yaml` |

```
 checkout pods ──/metrics──▶ vmagent ──▶ VMSingle ◀──query── Grafana (SLO dashboard)
   │  (OTLP, next) ▶ OTel Collector ─┘      │  ▲
   │                                        │  └── YACE: ALB 5xx/latency, AWS billing (stub)
   │                                        ▼
   │                                     vmalert ──▶ Alertmanager ──▶ PagerDuty (page) / Slack (ticket)
   └──errors──▶ Sentry ──▶ Slack #checkout-alerts            Argo Rollouts AnalysisTemplate queries VMSingle too
 ALB access logs ──▶ S3 ──▶ Athena: monthly SLO report at the ingress
```

## SLOs

| | SLO1: availability | SLO2: latency |
|---|---|---|
| Objective | ≥ 99.9% of `/api/checkout` requests are not 5xx, per calendar month | P95 of `/api/checkout` ≤ 300 ms |
| Error budget | 0.1% of requests ≈ 43 min of full outage per 30 days | 5% of requests may be slower than 300 ms |
| Real-time SLI (alerts, canary) | `checkout:sli_error_ratio:rate5m/30m/1h/6h` from service metrics | `checkout:latency_p95_seconds:rate5m` from the histogram (buckets at 0.25 / 0.3 / 0.4 s) |
| Authoritative SLI ("at the ingress") | ALB access logs: `elb_status_code >= 500` | ALB access logs: `request + target + response processing time` |

### Why two measurement points

The SLO is defined **at the ingress** (the ALB), but ALB CloudWatch metrics have
no *path* dimension, so they cannot isolate `/api/checkout`. The plan:

* **ALB access logs** carry status, path and latency per request.
  `observability/athena-slo-report.sql` computes both SLOs for the month,
  including errors the service never sees (ALB-generated 502/503/504 when no
  target is healthy). This is the number in the monthly SLO report.
* Access logs land in S3 every 5 minutes, too slow for paging. Alerts and the
  canary analysis therefore use the **service's own metrics**, filtered on
  `route="/api/checkout"`. They are real-time, per pod, and per ReplicaSet
  (canary vs stable).
* The gap between the two (ALB-generated errors, ALB queueing time) is covered
  by YACE's `HTTPCode_ELB_5XX_Count` and `TargetResponseTime` p95 per load
  balancer (stub). The checkout ALB serves only this service, so LB-level is close enough there.

## Dashboard: "Checkout - SLOs"

`gitops/apps/checkout/base/dashboards/checkout-slo.json`, loaded automatically
by Grafana (ConfigMap label `grafana_dashboard: "1"`). Panels:

1. SLO1 availability over 30 days (red below 99.9%)
2. Error budget remaining (1 = untouched, 0 = spent)
3. SLO2 P95 latency now (red above 300 ms)
4. Burn rate over 1 h (orange at 6×, red at 14.4×: the paging thresholds)
5. Request rate by status code
6. 5xx ratio with the 2% alert line
7. P95 / P99 latency with the 300 ms SLO line
8. Canary vs stable 5xx ratio (one line per ReplicaSet). What the AnalysisTemplate sees during a rollout
9. Running versions (`checkout_build_info`). Shows a rollout progressing

## Alert rules

| # | Alert | Expression (summary) | For | Severity → route | Defined in |
|---|---|---|---|---|---|
| 1 | **CheckoutErrorBudgetBurn**: SLO burn | `(err_ratio_1h > 14.4×0.1% and err_ratio_5m > 14.4×0.1%) or (err_ratio_6h > 6×0.1% and err_ratio_30m > 6×0.1%)` | 2m | page → PagerDuty | `gitops/apps/checkout/base/monitoring.yaml` |
| 2 | **CheckoutHighErrorRate**: 5-min error rate > 2% | `checkout:sli_error_ratio:rate5m > 0.02` | 5m | page → PagerDuty | same |
| 3 | **DailyCostThresholdExceeded**: daily cost threshold | `increase(aws_billing_estimated_charges_maximum{currency="USD"}[24h]) > <daily budget>` (40 prod / 12 staging) | 30m | ticket → Slack #platform-cost | `gitops/platform/config/base/cost-alert.yaml` |
| + | CheckoutLatencyP95AboveSLO (SLO2 companion) | `checkout:latency_p95_seconds:rate5m > 0.3` | 10m | ticket → Slack | `gitops/apps/checkout/base/monitoring.yaml` |

Notes on the choices:

* **Alert 1 uses multi-window, multi-burn-rate** (Google SRE workbook). 14.4×
  over 1 h means 2% of the monthly budget is gone in an hour: page now. 6× over
  6 h catches slower leaks. The short window (5m / 30m) in each pair lets the
  alert resolve quickly once the cause is fixed, instead of firing for the full long window.
* **Alert 2's 2% threshold is also the canary abort threshold**
  (`AnalysisTemplate checkout-canary`, `error-rate <= 0.02`). A bad version is
  normally aborted by the canary on a slice of traffic before alert 2 would
  ever fire on full traffic.
* **Alert 3 is the in-cluster mirror** of the AWS Budgets daily budget
  (`modules/budget`, SNS + e-mail), which is the primary guardrail and also
  drives the `PROD_DEPLOY_FREEZE` toggle (COST_NOTES.md). `EstimatedCharges` is
  month-to-date; `increase(...[24h])` gives the last day's spend and handles the
  reset on the 1st.
* Every alert carries a `runbook_url` into ON-CALL.md.

### Alert routing (Alertmanager)

Stub: this goes into the chart's `alertmanager.config` once the PagerDuty and
Slack receivers exist.

```yaml
route:
  receiver: slack-checkout
  group_by: [alertname, namespace]
  routes:
    - matchers: [severity="page"]
      receiver: pagerduty-checkout
      continue: true            # also post to Slack for context
    - matchers: [alertname="DailyCostThresholdExceeded"]
      receiver: slack-platform-cost
receivers:
  - name: pagerduty-checkout
    pagerduty_configs: [{ routing_key_file: /etc/alertmanager/secrets/pagerduty/key }]
  - name: slack-checkout
    slack_configs: [{ api_url_file: /etc/alertmanager/secrets/slack/checkout, channel: "#checkout-alerts" }]
  - name: slack-platform-cost
    slack_configs: [{ api_url_file: /etc/alertmanager/secrets/slack/platform, channel: "#platform-cost" }]
```

The receiver keys are files mounted from a Secret that External Secrets syncs
from Secrets Manager. They are not in this repository.

## Sentry (application errors)

* The DSN is in Secrets Manager (`zenith/<env>/checkout/sentry-dsn`) and reaches
  the pod as `SENTRY_DSN` through the `checkout` ExternalSecret.
* SDK settings to ship next: `environment = DEPLOY_ENV`, `release = <semver>`
  (the same version `/version` reports, so a new error is tied to the rollout
  that introduced it), traces sample rate 0.1, PII scrubbing on (card data must never leave the service).
* Sentry alert rules: **new issue in `production`** → Slack `#checkout-alerts`;
  **issue frequency > 50 events in 5 min** → PagerDuty. Errors that do not
  change the HTTP status, such as a failed webhook to a merchant, are caught
  here, not by the SLO alerts.
* Release health: Sentry's crash-free sessions per release is a second opinion
  next to the canary analysis.
