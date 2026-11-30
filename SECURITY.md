# Security baselines

How the platform meets each baseline. Every claim points at the file that
implements it. The last section lists every risk we accepted and why.

| Baseline | Where |
|---|---|
| IAM least privilege + GitHub OIDC | [IAM](#1-iam-least-privilege), [GitHub OIDC](#2-ci-identity-github-oidc-no-stored-keys) |
| IRSA for in-cluster access | [IRSA](#3-in-cluster-aws-access-irsa) |
| Secrets in AWS Secrets Manager, none in Git | [Secrets](#4-secrets) |
| Trivy fails on HIGH/CRITICAL | [Supply chain](#5-supply-chain-and-the-trivy-gate) |
| HTTPS everywhere | [HTTPS](#6-https-everywhere) |
| Cloudflare WAF in prod | [Edge](#7-edge-cloudflare-waf-origin-lock) |

## 1. IAM least privilege

Every role, who can assume it and what it can do:

| Role | Assumed by (trust) | Permissions | Defined in |
|---|---|---|---|
| `zenith-gha-ecr-publish` | GitHub OIDC, `sub = repo:dimitrius-cy@352975265/zenith-platform@1477985802:ref:refs/heads/main` only | push/pull on **one** ECR repository (+ `ecr:GetAuthorizationToken`, which cannot be scoped) | `bootstrap/github-oidc.tf` |
| `zenith-<env>-gha-deploy` | GitHub OIDC, `sub = repo:…:environment:<staging\|production>` only | read that ECR repository and its scan findings. **No EKS access** | `modules/github-deploy-role` |
| `<env>-assets-reader` (checkout runtime) | IRSA, `system:serviceaccount:checkout:checkout` only | `s3:ListBucket` + `s3:GetObject` on the assets bucket, `kms:Decrypt` on its key | `modules/assets/iam.tf` |
| `zenith-<env>-aws-load-balancer-controller` | IRSA, `kube-system:aws-load-balancer-controller` | AWS's published controller policy | `modules/eks/irsa.tf` |
| `zenith-<env>-karpenter-controller` | IRSA, `kube-system:karpenter` (Pod Identity trust removed) | module policy, scoped to cluster-tagged resources; `iam:PassRole` only for the node role | `modules/eks/karpenter.tf` |
| `zenith-<env>-external-secrets` | IRSA, `external-secrets:external-secrets` | `GetSecretValue`/`DescribeSecret` on `zenith/<env>/*`, decrypt with that env's key. No `ListSecrets` on `*` | `modules/eks/irsa.tf` |
| `zenith-<env>-vpc-cni` | IRSA, `kube-system:aws-node` | CNI policy (the node roles do **not** get it) | `modules/eks/irsa.tf` |
| Karpenter / MNG node roles | EC2 | worker + ECR read + SSM core (no SSH keys) | EKS module |
| Cluster admin | EKS access entry for `user/admin` | `AmazonEKSClusterAdminPolicy` | `envs/*/terraform.tfvars` |

Principles applied throughout:

* **Trust policies use `StringEquals` on both `sub` and `aud`**, never wildcards. A
  role trusted by "any service account" or "any branch" is the silent
  misconfiguration from Part 1, bug B2.
* The identity that runs `terraform apply` gets **no implicit cluster admin**
  (`enable_cluster_creator_admin_permissions = false`); admins are explicit access entries.
* Deterministic role names, so the gitops manifests reference them without
  copy-pasting outputs, and a reviewer can grep for every use.

## 2. CI identity: GitHub OIDC, no stored keys

* The repository has **no secrets**. Only non-sensitive variables: account ID and role ARNs.
* A job gets AWS credentials only if it has `permissions: id-token: write` and
  its token's `sub` matches a role's trust policy. Credentials last one hour
  and are scoped to that job (Part 3, root cause B).
* **The `sub` names the repository by ID, not only by name.** This repository
  issues *immutable* subjects: `repo:dimitrius-cy@352975265/zenith-platform@1477985802:…`
  (owner ID and repository ID). If the repository were deleted and someone
  re-created one with the same name, its tokens would carry a different ID and be
  refused. The trust policies match the exact prefix
  (`github_oidc_subject_prefix`, read from
  `gh api repos/<repo>/actions/oidc/customization/sub`). The first CI run on
  2026-11-30 failed with `Not authorized to perform sts:AssumeRoleWithWebIdentity`
  because the roles still expected the name-only format. CloudTrail showed the
  subject GitHub actually sent (`userIdentity.userName`), and the trust policies were fixed to match it.
* **The approval gate is enforced twice.** GitHub only issues a token with
  `sub = …:environment:production` to a job whose environment protection rules
  passed (required reviewer). The prod deploy role trusts only that `sub`, so
  without the approval there is no credential.
* Workflows default to `permissions: {}`; each job requests only what it needs.
  `persist-credentials: false` is set wherever the job does not push.
* Every third-party action is **pinned to a full commit SHA** (a tag can be moved).
* CI holds **no Kubernetes credentials at all**. Argo CD pulls from Git, so a
  compromised workflow can at most open a commit, which is visible, reviewable
  and revertable. It cannot `kubectl` anything.

## 3. In-cluster AWS access: IRSA

* Every pod that calls AWS does so through IRSA: a projected service-account
  token exchanged with STS for a role bound to exactly one `namespace:serviceaccount`.
* **Nodes don't lend their role to pods.** IMDSv2 is required with hop limit 1
  on both the managed node group and Karpenter nodes (`EC2NodeClass.metadataOptions`),
  so a container cannot reach the instance metadata service.
* `automountServiceAccountToken: false` on checkout: the app never calls the
  Kubernetes API. The IRSA token is a separate projected volume and still works.
* One mechanism everywhere. Karpenter's module defaults to EKS Pod Identity;
  we replaced its trust with IRSA (`modules/eks/karpenter.tf`), so there is one
  thing to audit and no pod-identity agent to run.

## 4. Secrets

* **Source of truth: AWS Secrets Manager**, one KMS key per environment
  (`modules/secrets`). Terraform creates the secret *names* only. Values are
  written out of band (`aws secretsmanager put-secret-value`), so they never
  appear in Git, in plan files or in Terraform state.
* **Delivery: External Secrets Operator.** `ExternalSecret` objects in Git hold
  references (`zenith/prod/checkout/postgres`), not values. The
  `ClusterSecretStore` may only be used from the `checkout` and `external-dns` namespaces.
* Secrets in use: Postgres credentials, Sentry DSN (checkout), Cloudflare API
  token (external-dns, scoped to `Zone.DNS:Edit` on one zone).
* Terraform's own Cloudflare token comes from `CLOUDFLARE_API_TOKEN` in the
  operator's shell, never from a file (`provider "cloudflare" {}` has no arguments).
* `.gitignore` blocks `.env*`, `*.pem`, `*.key`, `*secret*.tfvars`. Budget alert
  e-mails are passed with `TF_VAR_budget_alert_emails`, not committed.

## 5. Supply chain and the Trivy gate

| Control | Where |
|---|---|
| **Trivy image scan, `--exit-code 1 --severity HIGH,CRITICAL`, before `docker push`**. A failing image never reaches ECR; no `continue-on-error` | `.github/workflows/ci.yml`, job `build` |
| Trivy SARIF to the GitHub Security tab (MEDIUM and above, informational) | same |
| Trivy IaC scan of every Terraform root, **after** `terraform validate` (Part 1 lesson: invalid code hides findings) | `.github/workflows/iac.yml` |
| Trivy Kubernetes checks on the rendered manifests | `iac.yml`, job `gitops` |
| ECR scan on push, re-checked by the deploy job before promotion (real-cluster mode) | `bootstrap/ecr.tf`, `ci.yml` |
| Immutable ECR tags; deployments reference **digests**, never tags | `bootstrap/ecr.tf`, `gitops/apps/checkout/overlays/*` |
| Base images pinned by digest; distroless `static:nonroot` runtime (no shell, no package manager): 0 HIGH/CRITICAL today | `app/Dockerfile` |
| Restricted Pod Security on the namespace; read-only root FS, all capabilities dropped, seccomp `RuntimeDefault`, UID 65532 | `gitops/apps/checkout/base` |

**Next:** sign images with cosign (keyless, GitHub OIDC) and verify signatures at
admission (Kyverno / ECR signing); attach the SBOM as an attestation; Renovate
for digest and action-SHA bumps.

## 6. HTTPS everywhere

| Hop | Protection |
|---|---|
| Client → Cloudflare | `always_use_https`, TLS ≥ 1.2, TLS 1.3 on, HSTS (1 year, includeSubDomains). SaaS hostnames get their own DV certificate (`min_tls_version 1.2`) |
| Cloudflare → ALB | ALB has **only** an HTTPS:443 listener (no port 80 at all), policy `ELBSecurityPolicy-TLS13-1-2-2021-06`, ACM certificate. Zone SSL mode **Full (strict)**: the origin certificate is validated |
| Cloudflare → ALB (merchant hostnames) | **Full** (encrypted, hostname not validated). See accepted risks |
| ALB → pod | Plain HTTP on 8080 inside the VPC (private subnets, NetworkPolicy allows only the VPC CIDR). See accepted risks |
| App → Postgres | `sslmode=verify-full` in prod, enforced by validation of the `postgres` variable |
| Anything → S3 | Bucket policies deny `aws:SecureTransport = false` and TLS < 1.2 |
| Admin → EKS API | Private endpoint only in prod; IAM-authenticated public endpoint limited to admin CIDRs in staging |

## 7. Edge: Cloudflare WAF, origin lock

* **Prod:** Cloudflare Managed Ruleset + OWASP Core Ruleset on every hostname
  of the zone, merchant custom hostnames included, except staging. Per-IP rate
  limit on `/api/checkout` against card testing (`modules/edge/zone.tf`).
* **Origin lock:** the ALB security group accepts 443 **only from Cloudflare's IP
  ranges** (read from Cloudflare at plan time), so the WAF cannot be bypassed
  by calling the ALB directly.
* **Staging: no WAF** (README, Key Decisions). Risk: staging is internet-facing
  without L7 filtering, and WAF false positives are discovered only in prod.
  Mitigations: origin lock still applies, staging holds no customer data, and
  the next step is Cloudflare Access in front of staging.

## 8. Network and cluster

* Nodes and pods in private subnets; only the ALB and NAT gateways sit in public subnets.
* `default-deny` NetworkPolicy in `checkout`, enforced by the VPC CNI policy agent;
  allowed: ingress 8080 from the VPC, egress DNS, 443, and 5432 to the VPC.
* VPC flow logs (all traffic) to S3; ALB access logs to S3; EKS control-plane
  logs: all five types in prod.
* Kubernetes Secrets envelope-encrypted with KMS; prod cluster has deletion protection.
* Argo CD UI is not exposed (port-forward only). AppProject `checkout` can deploy
  only to its namespace and cannot create cluster-scoped objects other than its Namespace.

## Accepted risks

Every Trivy exception is listed here with its reason. Exceptions in our own code
sit inline (`# trivy:ignore:<ID>` next to the resource); exceptions in upstream
modules are in `.trivyignore.yaml` (staging-only ones in `envs/staging/.trivyignore.yaml`).

| Risk | Why accepted | Next step |
|---|---|---|
| State bucket uses SSE-S3, not a CMK (AWS-0132) | Only admins and Terraform read state; a CMK costs $1/month without changing who can read | CMK with an admin-only key policy |
| No S3 access logs on the state and log buckets (AWS-0089) | Would need another bucket that itself has no logging; CloudTrail covers management events | CloudTrail S3 data events for the state bucket |
| Log buckets use SSE-S3 (AWS-0132) | AWS log delivery (S3 access logs, ALB logs) cannot write to SSE-KMS buckets | — |
| ECR encrypted with the AWS managed key (AWS-0033) | Images hold no secrets and are scanned; IAM controls pulls | CMK if images ever carry licensed IP |
| Node security group egress `0.0.0.0/0` (AWS-0104, upstream module) | Nodes pull public images and call AWS APIs through NAT; inbound is closed | Interface endpoints + registry pull-through cache, then restrict egress |
| Karpenter `iam:PassRole` (AWS-0342, upstream module) | Required to launch nodes; scoped to the node role with `iam:PassedToService = ec2` | — |
| Staging: public EKS endpoint (AWS-0040/0041), audit log only (AWS-0038) | Admin convenience and cost in a non-customer environment; endpoint IAM-authenticated and CIDR-restricted | Private endpoint + CloudShell VPC environment, as in prod |
| Merchant hostnames use SSL mode Full, not Full (strict) | Cloudflare sends SNI = merchant domain; the ALB cannot hold a certificate per merchant. Traffic is still encrypted, and the ALB accepts only Cloudflare IPs | Authenticated Origin Pulls (mTLS, ALB verify mode) |
| ALB → pod over HTTP inside the VPC | Private subnets, NetworkPolicy, no sensitive payload beyond what TLS-terminating ALBs normally see | HTTPS targets or a mesh with mTLS if a compliance scope (PCI) demands it |
| Staging and prod share one AWS account and one Cloudflare zone | Assessment budget; isolation is by VPC, IAM naming and zone ownership by prod | Separate accounts (AWS Organizations) and a staging zone (README, Key Decisions) |
| CI bot pushes promotion commits straight to `main` (no branch protection) | Single maintainer | GitHub App token + branch protection with a bypass rule for the deploy bot only |
| Prod WAF managed rulesets need Cloudflare Pro; the zone is on Free | Plan-only in this assessment | Pro plan for the production zone |

## Reporting a vulnerability

Open a private security advisory on this repository (Security → Advisories).
Please do not file public issues for vulnerabilities.
