# Plan artifacts

| File | Stack | Result |
|---|---|---|
| [`bootstrap.txt`](bootstrap.txt) | `bootstrap/` | `Plan: 12 to add`. **Applied** on 2026-11-30 (state bucket, ECR, GitHub OIDC, CI publish role) |
| [`bootstrap-oidc-subject.txt`](bootstrap-oidc-subject.txt) | `bootstrap/` | `Plan: 0 to add, 1 to change, 0 to destroy`. **Applied** on 2026-11-30: the CI publish role now trusts GitHub's immutable OIDC subject (`repo:owner@id/name@id`), see SECURITY.md §2 |
| [`prod.txt`](prod.txt) | `envs/prod` | `Plan: 161 to add, 0 to change, 0 to destroy`. Not applied. Cloudflare dry-run diagnostics at the end |
| [`staging.txt`](staging.txt) | `envs/staging` | `Plan: 135 to add, 0 to change, 0 to destroy`. Not applied |

Generated with Terraform 1.17.2, hashicorp/aws 6.74.0, cloudflare/cloudflare 5.29.0
(versions pinned in each root's `.terraform.lock.hcl`).

## How they were produced

```bash
export CLOUDFLARE_API_TOKEN=...                # real token, never committed; see "Cloudflare" below
terraform -chdir=envs/prod init
terraform -chdir=envs/prod plan -out=prod.tfplan
terraform -chdir=envs/prod show -no-color prod.tfplan > plans/prod.txt
```

## What is real and what is not

* **AWS: real.** The plans ran against account `953483531335` (eu-north-1) with
  read-only API calls (availability zones, EKS add-on versions, the ELB log
  account, the bootstrap ECR repository and GitHub OIDC provider). Remote state
  and S3 native locking were used (`envs/<env>/terraform.tfstate`, never written
  because nothing was applied).
* **Cloudflare: real API token, nothing created.** For every new
  `cloudflare_ruleset` the provider calls `POST /zones/<id>/rulesets?dry_run=true`:
  Cloudflare validates the ruleset against the zone and its plan and stores
  nothing. The zone was checked before and after the plan: same four managed
  rulesets, zero DNS records. The diagnostics are appended to the end of
  [`prod.txt`](prod.txt):
  * rate limiting on `/api/checkout`, the cache rules and the SaaS SSL rule:
    **accepted** on the Free plan, so their expressions are valid;
  * WAF managed rulesets Cloudflare Managed (`efb7b8c9…`) and OWASP (`4814384a…`):
    `not entitled to execute this managed ruleset`. They need the **Pro plan**,
    and `dimitrius.org` is on Free;
  * Cloudflare for SaaS (`cloudflare_custom_hostname`, fallback origin) has no
    dry run. A read of the zone answers `No quota has been allocated for this
    zone`, because SaaS is not enabled on it. Enabling it (SSL/TLS → Custom
    Hostnames → Enable) is free for the first 100 hostnames but asks for payment
    details, so an `apply` would fail on these two resources until it is enabled.
  * Staging creates only the ACM validation records and the Cloudflare-only
    security group, so its plan has no Cloudflare diagnostics.
* **Not applied:** EKS, NAT gateways, the ALB and the WAF cost real money
  (about $20/day for prod, see COST_NOTES.md), so the environments exist only as plans.
  The prod WAF managed rulesets also need a Cloudflare Pro plan (README, "Mocks").
