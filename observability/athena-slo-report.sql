-- Monthly SLO report measured AT THE INGRESS (ALB access logs), path-specific.
-- ALB CloudWatch metrics have no path dimension; access logs do. Logs are in
-- s3://zenith-prod-logs-953483531335/alb/ (Ingress annotation); the table is
-- the standard Athena ALB log table (AWS docs: "Querying ALB logs").
--
-- SLO1: availability of /api/checkout >= 99.9% (5xx from ALB or target = bad)
-- SLO2: P95 latency of /api/checkout <= 300 ms, where latency is
--       request_processing_time + target_processing_time + response_processing_time
WITH checkout AS (
  SELECT
    elb_status_code,
    -- -1 in a timing field = the ALB got no response from a target (e.g. 502/504):
    -- such requests count against availability but have no latency to measure.
    CASE WHEN target_processing_time >= 0
         THEN request_processing_time + target_processing_time + response_processing_time
    END AS latency_s
  FROM alb_logs
  WHERE day BETWEEN '2026/11/01' AND '2026/11/30'
    AND url_extract_path(request_url) = '/api/checkout'
)
SELECT
  count(*)                                                          AS requests,
  1 - (count_if(elb_status_code >= 500) * 1.0 / count(*))           AS availability,          -- SLO1 >= 0.999
  approx_percentile(latency_s, 0.95)                                AS p95_latency_seconds,   -- SLO2 <= 0.300 (NULLs ignored)
  1 - ((count_if(elb_status_code >= 500) * 1.0 / count(*)) / 0.001) AS error_budget_remaining
FROM checkout;
