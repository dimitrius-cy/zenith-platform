# Cost and performance notes

Prices below are approximate on-demand list prices for eu-north-1 (Stockholm)
at the time of writing. They show orders of magnitude for decisions; they are
not a quote. Spot prices vary by hour.

## Expected run-rate

| Item | Prod | Staging |
|---|---|---|
| EKS control plane ($0.10/h) | ~$73/mo | ~$73/mo |
| System node group | 3 × m7g.large ≈ $175/mo | 2 × t4g.medium ≈ $50/mo |
| Workload nodes (Karpenter) | 3–4 c/m 7g.large, mixed spot/on-demand ≈ $70–120/mo | spot only ≈ $15–25/mo |
| NAT gateways (hourly; data processing extra) | 3 ≈ $100/mo | 1 ≈ $35/mo |
| ALB | ≈ $25/mo + LCUs | ≈ $20/mo |
| CloudWatch (control plane logs), KMS keys, Secrets Manager | ≈ $30/mo | ≈ $8/mo |
| VictoriaMetrics storage (gp3) | 100 GiB ≈ $9/mo | 20 GiB ≈ $2/mo |
| **Total** | **≈ $500–550/mo (~$17–20/day)** | **≈ $200–215/mo (~$7/day)** |

Daily budgets are set above these run-rates (prod $40, staging $12): a doubling
alerts, normal noise does not.

What is actually applied in this assessment costs about $0: the state bucket
(KB of state), ECR (one ~20 MB image per build, lifecycle-capped), IAM and the
GitHub OIDC provider.

## Karpenter vs Cluster Autoscaler for this workload

Checkout traffic is **spiky and merchant-driven**: flash sales and campaign
launches multiply load for minutes to hours. It also carries a 300 ms P95 SLO.

| | Karpenter (chosen) | Cluster Autoscaler |
|---|---|---|
| Scale-out path | Pending pod → EC2 Fleet call for a right-sized instance, typically under a minute to Ready | Pending pod → bump an ASG's desired count → ASG launches its fixed type; one more control loop |
| Instance choice | Any type allowed by the NodePool (c/m/r, Graviton ≥ gen 7), chosen per batch of pending pods | Fixed per node group; diversity means many node groups |
| Spot | Price-capacity-optimized across dozens of types, interruption handling via SQS, replacement before reclaim | Possible with mixed-instance ASGs; interruption handling needs extra tooling (NTH) |
| Bin-packing / cost | Consolidation: replaces under-used nodes with cheaper or fewer ones | Only removes empty or under-utilized nodes; never right-sizes |
| Operational risk | Karpenter is in the critical path for capacity, so it runs on the fixed system node group with 2 replicas | Mature, simple, cloud-agnostic |

For a spiky, cost-sensitive, stateless service on AWS, Karpenter wins on
scale-out speed, spot diversity and consolidation. We still keep a small
**fixed** managed node group for the controllers (Karpenter cannot provision
the node it runs on). That group is fixed-size, so it needs no Cluster Autoscaler either.

## Cloudflare vs CloudFront at the edge

| | Cloudflare (chosen) | CloudFront |
|---|---|---|
| Merchant custom domains | **Cloudflare for SaaS**: one API call per merchant, DV certificate issued and renewed by Cloudflare, merchant only adds a CNAME. 100 hostnames free, then $0.10/hostname/month | CloudFront SaaS Manager (multi-tenant distributions) or ACM certificates per domain; works, but more moving parts on our side |
| WAF + DDoS + DNS | One product, one config, one bill; L3/4 DDoS included | AWS WAF ($5/web ACL + $1/rule + $0.60/M requests) + Shield + Route 53 |
| Pricing model | Flat plan price, no per-GB edge egress | Per-GB egress + per-request; origin fetch from AWS origins is free |
| AWS egress | Origin → Cloudflare is billed as AWS data transfer out | No charge for AWS origin → CloudFront |
| Lock-in / ops | DNS for the zone must be on Cloudflare | Native IAM, CloudWatch, Terraform-in-one-provider |

For a **checkout API**, responses are small JSON and mostly uncacheable, so
egress volume is low and CloudFront's free origin fetch saves little. The
deciding factor is multi-tenancy: custom hostnames with managed certificates
and WAF on every merchant domain, at flat cost. CloudFront would win for a
bandwidth-heavy, AWS-only workload such as video or large downloads.

## Node autoscaling policy

| Layer | Policy | File |
|---|---|---|
| Pods | HPA on CPU 70% (min 3 prod / 2 staging, max 30); scale-down stabilization 5 min against flapping after spikes | `gitops/apps/checkout/base/hpa.yaml` |
| Workload nodes | Karpenter NodePool `general`: arm64, c/m/r gen > 6, spot + on-demand in prod (spot only in staging); `consolidationPolicy: WhenEmptyOrUnderutilized`, `consolidateAfter: 2m`; at most 10% of nodes disrupted at once; `expireAfter: 720h` (monthly node refresh) | `gitops/platform/config` |
| Hard ceiling | NodePool `limits`: 200 vCPU prod, 16 vCPU staging. A runaway HPA or a bad deploy cannot buy unlimited nodes | same |
| Spot safety | Rollout spreads replicas across zones (hard) and capacity types (soft), and a PDB allows one disruption at a time, so a spot reclaim wave cannot take all replicas | `rollout.yaml`, `pdb.yaml` |
| Platform nodes | Fixed: 3 × m7g.large prod (one per AZ), 2 × t4g.medium staging | `envs/*/terraform.tfvars` |

**Next for flash sales:** a low-priority "headroom" Deployment (pause pods) that
real pods preempt instantly while Karpenter adds nodes in the background. This
hides the ~60 s node start from the latency SLO. Also scheduled minimum replicas
ahead of known merchant campaigns.

## Asset caching

* Static assets use fingerprinted file names (`/assets/app.3f9c1a.js`). The
  Cloudflare cache rule caches `/assets/*` at the edge for 30 days
  (`modules/edge/zone.tf`). The origin is expected to send
  `Cache-Control: public, max-age=31536000, immutable` for them. The demo app does
  not implement the assets endpoint yet (README, "Mocks").
* `/api/*` is explicitly **never** cached: per-request, may contain customer data.
* On a cache miss the service reads the object from the private assets bucket
  through its IRSA role (Part 1 module). S3 bucket keys cut KMS requests on
  those reads by up to 99%, and the S3 gateway endpoint keeps the traffic off
  NAT (no NAT data-processing charge).
* Next: Cloudflare Tiered Cache (free) so only upper-tier data centers ask the
  origin, which pushes the hit ratio higher for merchants with global traffic.

## Daily budget guardrail

1. **Budget:** an AWS Budgets **DAILY** cost budget per environment, filtered by
   the `Environment` cost allocation tag that every resource carries via provider
   `default_tags`. Thresholds: 80% and 100% of the daily limit (`modules/budget`).
   One-time prerequisite: activate `Environment` as a cost allocation tag
   (`aws ce update-cost-allocation-tags-status`).
2. **Alert:** Budgets notifies an encrypted SNS topic plus e-mail. The same
   signal is mirrored in Alertmanager (`DailyCostThresholdExceeded`, dashboards.md, alert 3).
3. **Pipeline toggle: pause prod deploys.** Repository variable `PROD_DEPLOY_FREEZE`:

   ```bash
   gh variable set PROD_DEPLOY_FREEZE --body true    # freeze: deploy-prod is skipped, a warning job explains why
   gh variable set PROD_DEPLOY_FREEZE --body false   # unfreeze
   ```

   Staging keeps deploying, so fixes can still be validated. Rollbacks are not
   blocked: `rollback.yml` does not check the freeze.

   Why freeze deploys on a cost alert: the most common cause of a sudden cost
   jump is a change we shipped (a replica or log-volume explosion, a NodePool
   change). Freezing stops the next change from compounding it while on-call
   investigates. The freeze does not cut existing spend. The NodePool `limits`
   cap compute.
4. **Next:** an SNS-subscribed Lambda that flips `PROD_DEPLOY_FREEZE` through the
   GitHub API (GitHub App token in Secrets Manager), so the freeze is automatic
   and on-call only has to lift it.

## Where else the money goes (and what we did)

* **NAT data processing** is the classic surprise. The S3 gateway endpoint is
  free and carries ECR layer pulls (layers live in S3) and assets traffic. Next:
  ECR API/DKR interface endpoints once pull volume justifies their hourly cost.
* **Staging**: 2 AZs, one NAT, spot-only workloads, audit-only control plane
  logs, 14-day log retention, smaller nodes. About 40% of prod.
* **Logs**: flow logs to S3 as Parquet (cheaper to store and to query with
  Athena than CloudWatch), lifecycle expiry on every log bucket.
* **ECR**: lifecycle keeps the newest 200 images (rollback window) and drops
  untagged layers after 7 days.
