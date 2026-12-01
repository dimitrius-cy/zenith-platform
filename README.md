# Zenith AI: multi-tenant checkout platform

A slice of a commerce platform: one shared checkout backend on **AWS EKS**,
fronted by **Cloudflare** (DNS, WAF, Cloudflare for SaaS custom hostnames for
merchants), built and promoted by **GitHub Actions**, deployed by **Argo CD**
with **Argo Rollouts** canaries. Infrastructure is **Terraform**, for prod and staging.

```mermaid
flowchart LR
  subgraph users["Merchants & shoppers"]
    C["shopper"]
  end
  CF["Cloudflare<br/>DNS · WAF · SaaS certs · cache"]
  subgraph aws["AWS eu-north-1 · VPC per env"]
    ALB["ALB<br/>AWS LB Controller"] -->|"weighted stable/canary"| P["checkout pods<br/>Argo Rollouts"]
    P -->|IRSA| S3[("assets bucket<br/>SSE-KMS")]
    P -.->|stub| PG[("Postgres")]
    ESO["External Secrets"] -->|IRSA| SM[("Secrets Manager")]
    K["Karpenter"] -->|"EC2 Fleet"| N["workload nodes<br/>Graviton spot/on-demand"]
    A["Argo CD"]
  end
  ECR[("ECR zenith/checkout<br/>shared by both envs")]
  subgraph gh["GitHub"]
    G[("this repo<br/>gitops/")]
    CI["Actions: test → build → Trivy → ECR → promote"] -->|"commit digest"| G
  end
  C -->|"pay.merchant.com / checkout.dimitrius.org"| CF
  CF -->|"HTTPS 443<br/>Cloudflare IPs only"| ALB
  A -->|pull| G
  CI -->|"OIDC, push"| ECR
  P -.->|"pull by digest"| ECR
```

## Deliverables

| Part | What | Where |
|---|---|---|
| 1 | Fixed `assets` module, bug report, plan output | [`modules/assets`](modules/assets), [`docs/part1-terraform-module-bugs.md`](docs/part1-terraform-module-bugs.md), [`docs/part1-evidence/`](docs/part1-evidence) |
| 2 | Terraform modules, `envs/{staging,prod}` with remote state, variables, tags; plan artifacts | [`modules/`](modules), [`envs/`](envs), [`bootstrap/`](bootstrap), [`plans/`](plans) |
| 3 | Pipeline debug: both root causes, dependency, fix order, corrected workflow | [`docs/part3-pipeline-debug.md`](docs/part3-pipeline-debug.md) |
| 4 | CI, Argo CD app-of-apps with sync waves, Rollout canary, gates, rollback | [`.github/workflows/ci.yml`](.github/workflows/ci.yml), [`gitops/`](gitops), [`gitops/apps/checkout/base/rollout.yaml`](gitops/apps/checkout/base/rollout.yaml), [`scripts/`](scripts) |
| 4 | Containerised service with `/healthz` | [`app/`](app) |
| 5 | Observability, security, cost | [`dashboards.md`](dashboards.md), [`SECURITY.md`](SECURITY.md), [`COST_NOTES.md`](COST_NOTES.md) |
| 6 | Backups, DR, on-call | [`ON-CALL.md`](ON-CALL.md) |
| — | Technical questions Q1, Q3, Q5 | [`docs/technical-questions.md`](docs/technical-questions.md) |

## What is real and what is mocked

Read this before anything else.

| Component | Status |
|---|---|
| `bootstrap/`: state bucket, shared ECR, GitHub OIDC provider, CI publish role | **Applied** in AWS account 953483531335 ([`plans/bootstrap.txt`](plans/bootstrap.txt)) |
| `envs/prod`, `envs/staging` | **Real `terraform plan`** against the account (161 / 135 resources). **Not applied**: EKS, NAT and the ALB cost ~$25/day for both |
| CI: test, build, Trivy gate, push to ECR with sha + semver tags | **Real**, runs on every push to `main` |
| CI: approval gates (GitHub environments with required reviewer) and Git promotion commits | **Real** |
| CI: health gate | **Mock mode** while `CLUSTER_ENABLED=false` (no cluster): verifies the rendered desired state (overlay renders, schema-valid incl. CRDs, Rollout uses exactly the promoted digest). Real mode (polls `/version` + `/healthz` through Cloudflare) is implemented in [`scripts/health-gate.sh`](scripts/health-gate.sh) and switched on per environment with `CLUSTER_ENABLED=true` |
| CI: automatic rollback on a failed health gate | **Real** (git revert of the promotion commit) |
| Argo CD, Rollouts, Karpenter, LB Controller, External Secrets, external-dns, VictoriaMetrics | **Declared and validated** (kubeconform with CRD schemas, Trivy), not running: no cluster |
| Cloudflare | **Plan only, checked by the Cloudflare API.** The plans ran with a real API token, and Cloudflare dry-ran every new ruleset (`POST …/rulesets?dry_run=true`, nothing stored). Rate limiting, cache rules and the SaaS SSL rule **passed on the Free plan**. The prod WAF managed rulesets (Cloudflare Managed, OWASP) were **rejected**: `not entitled to execute this managed ruleset` ([`plans/prod.txt`](plans/prod.txt), end). They need the Pro plan, and `dimitrius.org` is on Free. Cloudflare for SaaS (fallback origin, custom hostname) has no dry run and is **not enabled** on the zone; the API answers `No quota has been allocated for this zone`. Enabling it is free for the first 100 hostnames but asks for payment details, so it was left off |
| Stub merchant `pay.acme-merchant.example` | Reserved `.example` domain: a placeholder until a real merchant onboards |
| Postgres | **Stub variable** (validated, TLS required), not provisioned. Backup design in ON-CALL.md |
| App: assets from S3, Postgres, Sentry SDK | **Not implemented** in the demo service. The IRSA role, secrets and config wiring exist |
| OTel Collector, YACE, Athena SLO report, Alertmanager receivers | **Stubs** in [`observability/`](observability) and dashboards.md |
| `cluster_admin_cidrs` in staging | `203.0.113.0/24` (TEST-NET placeholder for the admin VPN) |

**What would ship next, in order:** apply staging and switch its health gate
to real mode; cosign signing with admission verification; Cloudflare Pro and
Cloudflare for SaaS enabled on the zone, then Authenticated Origin Pulls; separate AWS accounts and a
staging zone; automatic deploy freeze (Budgets → SNS → Lambda → GitHub variable);
OTel tracing and the Sentry SDK.

## Key Decisions

**1. Staging: isolated VPC in the same AWS account (not a separate account).**
Staging gets its own VPC (10.30/16, non-overlapping with prod's 10.20/16), its
own cluster, IAM roles prefixed per environment, and its own state key.
*Tradeoff:* a separate account is the stronger boundary. IAM mistakes, service
quotas, an account-wide misconfiguration or a compromised staging admin cannot
reach prod, and billing splits for free. It also costs a second bootstrap, a
cross-account ECR pull policy and AWS Organizations, none of which an
assessment account has. The design keeps the move cheap: every root is
parameterised by account (`allowed_account_ids`), so moving staging means a
new tfvars file and an ECR repository policy, with no code changes. For a real
platform with card data (PCI scope), I would use separate accounts from day one.

**2. One shared ECR repository; build once, promote the digest.**
CI builds an image once per commit and promotes **the same digest** to staging
and then prod. Tags are immutable, and manifests reference `repo@sha256:…`.
*Tradeoff:* separate repositories per environment give a hard boundary (staging
CI could never push something prod pulls) at the price of copying images
between repos, and the copy is a second artifact that has to be re-verified.
With one repo, "what passed staging" is byte-for-byte "what runs in prod". The
boundary moves to IAM: only `main` can push, and deploy roles are read-only.

**3. Terraform stops at the cluster boundary; Argo CD owns everything inside.**
No `kubernetes` or `helm` provider. Terraform creates AWS resources (cluster,
IAM, queues, certificates) with deterministic names. Argo CD installs
controllers and the app from `gitops/`. *Tradeoff:* bootstrapping needs three
manual commands per cluster (install Argo CD, apply the root app). In return
`plan` never needs a reachable cluster (one reason these plans could run at
all), there is no provider-ordering problem on create or destroy, and
in-cluster drift is corrected by Argo CD instead of being reported by Terraform.

**4. Pull-based GitOps: CI has no cluster credentials.**
A deploy is a Git commit that changes the digest in an overlay. Argo CD pulls
it. The health gate checks the service from outside (Cloudflare → ALB →
`/version`), and rollback is a `git revert`. *Tradeoff:* the gate observes the
outcome indirectly and waits for a sync interval. In return a compromised
workflow cannot touch a cluster, every deploy and rollback is a reviewable
commit, the prod EKS endpoint can be private-only, and the deploy IAM roles
can only read ECR.

**5. Approval gates enforced by IAM, not just by the workflow file.**
GitHub environments `staging` and `production` require a reviewer. The deploy
role of each environment trusts only `repo:…:environment:<env>`, a token
GitHub issues only after approval. *Tradeoff:* environment-scoped roles mean
one role per environment, and the build job must *not* declare an environment
(it would change its token subject). Editing the YAML to skip the approval
gets you nothing: the job then has no AWS identity.

**6. Capacity: a small tainted managed node group for the platform, Karpenter for everything else.**
*Tradeoff:* the fixed group costs money while idle (3 × m7g.large in prod), but
Karpenter cannot provision the node it runs on, and Argo CD and CoreDNS must
survive Karpenter being broken. Workloads get Karpenter's speed, spot
diversity and consolidation (COST_NOTES.md compares it with Cluster Autoscaler).

**7. IRSA everywhere, including Karpenter (overriding the module's Pod Identity default).**
*Tradeoff:* Pod Identity is AWS's newer path, with no per-cluster OIDC trust and
reusable roles. IRSA is what the assessment asks for and what the Part 1
module uses. One mechanism means one audit surface and one fewer agent
DaemonSet. It costs a trust-statement override in `modules/eks/karpenter.tf`,
documented there.

**8. One Cloudflare zone, zone-wide config owned by prod; SaaS traffic uses Full, not Full (strict).**
Cloudflare allows one ruleset per zone and phase, so prod owns zone settings,
WAF, cache and rate limits, and excludes staging by hostname. Merchant traffic
reaches the ALB with SNI = the merchant's domain, so strict validation would
need an ALB certificate per merchant. *Tradeoff:* coupling between environments
in one zone, and unverified origin hostnames for SaaS traffic. Mitigated by the
Cloudflare-only security group; next steps are a staging zone and Authenticated
Origin Pulls (SECURITY.md, accepted risks).

**9. arm64 (Graviton) only.**
Native arm64 build on GitHub's arm64 runner (no QEMU), arm64-only NodePool.
*Tradeoff:* a smaller spot pool than "any architecture", and any amd64-only
dependency is a blocker. In return ~20% better price/performance, and the
same architecture as developers' Apple Silicon laptops.

## Staging decisions (Part 2)

| Question | Decision | Why |
|---|---|---|
| Account vs VPC | Isolated VPC, same account | Key Decision 1 |
| Node sizing | System group **2 × t4g.medium** (2 vCPU / 4 GiB, burstable) vs prod 3 × m7g.large; workloads spot-only, NodePool limit 16 vCPU (prod 200); 2 AZs, 1 NAT | The same controllers as prod, one replica each, need ~1.5 vCPU / 2.6 GiB of requests. Two nodes so a node replacement does not take Karpenter and CoreDNS down together. Staging is idle most of the day, which suits burstable CPU credits |
| ECR | Shared with prod | Key Decision 2 |
| WAF | **None in staging** | Managed WAF rulesets need a paid plan per zone, and staging carries no customer data or payments. **Risk:** staging is internet-facing without L7 filtering, and a WAF false positive (a rule blocking a legitimate checkout payload) is first discovered in prod. Mitigations: origin lock to Cloudflare IPs, nothing sensitive in staging, and the prod canary limits the blast radius of a WAF-related failure. Next: Cloudflare Access in front of staging, and running the prod WAF in log mode against staging traffic to catch false positives early |
| Same as prod, deliberately | Kubernetes version, modules, manifests, canary analysis, IRSA, secrets path | Staging exists to catch what prod would hit |

## Terraform: exact commands

Requirements: Terraform ≥ 1.10 (tested with 1.17.2), AWS credentials for
account 953483531335 (`aws sts get-caller-identity`), and for `envs/*` a
Cloudflare API token with Zone DNS / Zone Settings / Zone WAF / SSL and
Certificates edit on `dimitrius.org`.

### 1. Bootstrap (once per account; already done)

```bash
cd bootstrap
printf 'terraform {\n  backend "local" {}\n}\n' > backend_override.tf   # first run: the state bucket does not exist yet
terraform init
terraform plan -out=bootstrap.tfplan
terraform apply bootstrap.tfplan
rm backend_override.tf
terraform init -migrate-state -force-copy                                # move state into the bucket it just created
terraform plan                                                            # "No changes" = done
```

### 2. Environments

```bash
export CLOUDFLARE_API_TOKEN=...                                           # from your password manager, never a file
export TF_VAR_budget_alert_emails='["oncall@example.com"]'                # optional, not committed

terraform -chdir=envs/staging init
terraform -chdir=envs/staging plan -out=staging.tfplan
terraform -chdir=envs/staging apply staging.tfplan

terraform -chdir=envs/prod init
terraform -chdir=envs/prod plan -out=prod.tfplan
terraform -chdir=envs/prod apply prod.tfplan
```

`terraform.tfvars` in each directory is loaded automatically. Then, per cluster:

```bash
aws secretsmanager put-secret-value --secret-id zenith/staging/platform/cloudflare-api-token --secret-string '...'
aws secretsmanager put-secret-value --secret-id zenith/staging/checkout/postgres --secret-string '{"username":"...","password":"..."}'
aws secretsmanager put-secret-value --secret-id zenith/staging/checkout/sentry-dsn --secret-string '...'
aws ce update-cost-allocation-tags-status --cost-allocation-tags-status TagKey=Environment,Status=Active   # once per account

aws eks update-kubeconfig --name zenith-staging --region eu-north-1
helm install argocd argo/argo-cd --version 10.20.2 -n argocd --create-namespace -f gitops/bootstrap/argocd-values.yaml
kubectl apply -n argocd -f gitops/bootstrap/root-staging.yaml
gh variable set CLUSTER_ENABLED --env staging --body true                  # health gate switches to real mode
```

Prod's API endpoint is private: run the cluster commands from a CloudShell VPC
environment in the prod VPC.

### Checks (CI runs the same in `iac.yml`)

```bash
terraform fmt -check -recursive
terraform -chdir=envs/prod validate           # before scanning: invalid code hides findings (Part 1)
tflint --init && tflint --recursive
trivy config --ignorefile .trivyignore.yaml --tf-vars envs/prod/terraform.tfvars envs/prod
trivy config --ignorefile envs/staging/.trivyignore.yaml --tf-vars envs/staging/terraform.tfvars envs/staging
```

## How CI artifacts flow into a deploy

```mermaid
flowchart LR
  A[push to main] --> T[test<br/>vet, race tests]
  T --> B[build on arm64<br/>docker build → Trivy gate → push]
  B -->|image sha-abc1234 + 1.0.N<br/>output: digest| S{approve<br/>staging}
  S --> SP[promote: commit digest to<br/>overlays/staging] --> SH[health gate]
  SH -->|fail| SR[git revert promotion]
  SH -->|pass| PA{approve<br/>production}
  PA -->|PROD_DEPLOY_FREEZE≠true| PP[promote: commit digest to<br/>overlays/prod] --> PH[health gate]
  PH -->|fail| PR[git revert promotion]
  PH -->|pass| TAG[git tag v1.0.N]
  SP -.->|Argo CD pulls| K1[(staging cluster<br/>Rollout canary)]
  PP -.->|Argo CD pulls| K2[(prod cluster<br/>Rollout canary)]
```

1. **Build artifact:** one OCI image per commit, built natively for arm64 from
   `app/`, scanned by Trivy **before** it is pushed (HIGH/CRITICAL fails the job,
   no push). Pushed to ECR `zenith/checkout` with two immutable tags:
   `sha-<7>` (traceability to the commit) and semver `MAJOR.MINOR.<run>` from
   `app/VERSION`, which `/version` also reports. The **digest** is the job output.
2. **Promotion artifact:** a commit `deploy(<env>): checkout <semver>` that
   changes only `images[].digest` in `gitops/apps/checkout/overlays/<env>`.
   Argo CD syncs it; Argo Rollouts shifts traffic 10 → 25 → 50 → 100% (prod)
   while the AnalysisTemplate checks 5xx ≤ 2% and P95 ≤ 300 ms on the canary pods only.
3. **Gates:** approval (GitHub environment) → promotion → health gate. Prod
   `needs` staging, so prod cannot start before staging's health gate has passed.
4. **Rollback:** automatic on a failed gate (git revert). Manual, one command:

   ```bash
   gh workflow run rollback.yml -f environment=production      # or: scripts/rollback.sh prod && git push
   ```

5. **Release marker:** `git tag v<semver>` once prod is healthy.

## Local development

```bash
cd app && go test -race ./...                       # unit tests
docker build -t checkout:dev app/                    # same Dockerfile as CI
docker run --rm -p 8080:8080 checkout:dev && curl -i localhost:8080/healthz
trivy image --severity HIGH,CRITICAL checkout:dev
kubectl kustomize gitops/apps/checkout/overlays/staging   # what Argo CD would apply
```

## Repository layout

```
bootstrap/            account-level: state bucket, ECR, GitHub OIDC, CI publish role (applied)
modules/
  assets/             Part 1: private S3 assets bucket + IRSA reader role (fixed)
  network/ eks/ edge/ log-bucket/ secrets/ budget/ github-deploy-role/
  platform/           composition of all of the above = one environment
envs/{staging,prod}/  thin roots: backend, providers, tags, tfvars
plans/                plan artifacts
app/                  checkout service (Go) + Dockerfile
.github/workflows/    ci.yml (build → deploy), rollback.yml, iac.yml (static checks)
gitops/               Argo CD bootstrap, app-of-apps per cluster, platform add-ons, checkout Rollout
scripts/              promote.sh, health-gate.sh, rollback.sh
observability/        OTel Collector / YACE / Athena stubs (dashboards.md)
docs/                 Part 1 and Part 3 write-ups with evidence, technical questions
```

Tool versions used: Terraform 1.17.2, AWS provider 6.74.0, Cloudflare provider
5.29.0, terraform-aws-modules eks 21.30.2 / vpc 6.9.0 / iam 6.11.3, EKS 1.37,
Argo CD 3.6 (chart 10.20.2), Argo Rollouts 1.10, Karpenter 1.15.3, Go 1.27, Trivy 0.76.2.
