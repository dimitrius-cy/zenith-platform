# Plan artifacts

| File | Stack | Result |
|---|---|---|
| [`bootstrap.txt`](bootstrap.txt) | `bootstrap/` | `Plan: 12 to add`. **Applied** on 2026-11-30 (state bucket, ECR, GitHub OIDC, CI publish role) |
| [`prod.txt`](prod.txt) | `envs/prod` | `Plan: 161 to add, 0 to change, 0 to destroy`. Not applied |
| [`staging.txt`](staging.txt) | `envs/staging` | `Plan: 135 to add, 0 to change, 0 to destroy`. Not applied |

Generated with Terraform 1.17.2, hashicorp/aws 6.74.0, cloudflare/cloudflare 5.29.0
(versions pinned in each root's `.terraform.lock.hcl`).

## How they were produced

```bash
export CLOUDFLARE_API_TOKEN=<placeholder>      # see "Cloudflare" below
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
* **Cloudflare: placeholder token.** Planning Cloudflare resources needs no API
  reads except the public IP-ranges endpoint. One plan warning is expected:
  `failed to make http request for the dry run` (401). The provider asks the
  Cloudflare API to dry-run new rulesets and needs a real token for it. Rule
  expressions are therefore validated by Cloudflare on `apply`, not in these files.
* **Not applied:** EKS, NAT gateways, the ALB and the WAF cost real money
  (about $20/day for prod, see COST_NOTES.md), so the environments exist only as plans.
  The prod WAF managed rulesets also need a Cloudflare Pro plan (README, "Mocks").
