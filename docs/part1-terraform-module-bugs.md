# Part 1 — Bug report: `modules/assets`

The module provisions a **private** S3 asset bucket and the **IRSA role** an EKS
service account uses to read it. It was received with known bugs; this document
lists every issue found, what it caused, and how it was fixed.

* Original code, imported verbatim: commit `2fd0aff`
* Every fix is its own commit (hashes in the table), so each diff can be reviewed in isolation.
* Raw evidence (validate / Trivy / plan output): [`docs/part1-evidence/`](part1-evidence/)

Tooling used: Terraform 1.17.2, hashicorp/aws 6.74.0, Trivy 0.76.2, TFLint 0.66.0 (+ aws ruleset 0.50.0).

## Summary

| # | Issue | Category | Effect | Fix | Commit |
|---|---|---|---|---|---|
| B1 | `role = aws_iam_role.reader.id`: the resource is called `assets_reader` | **Breaks `terraform plan`** | `Reference to undeclared resource` | Reference `aws_iam_role.assets_reader` | `a12c008` |
| B2 | `data.aws_iam_policy_document.irsa` is used but never declared | **Breaks `terraform plan`** | `Reference to undeclared resource`; no trust policy exists at all | Declare the IRSA trust policy, scoped to one service account (`sub`) and to STS (`aud`) | `7e72ceb` |
| B3 | Inline policy `Action = "s3:*"`, `Resource = "*"` on a *reader* role | **Silent misconfiguration** (Trivy AWS-0345 HIGH) | Workload can write, delete, re-ACL and change policies on **every bucket in the account**, Terraform state included. Plan and apply are green, so nobody notices | `s3:ListBucket` on the bucket, `s3:GetObject` on its objects, `kms:Decrypt` on its key | `f7a6189` |
| B4 | `acl = "public-read"` on a bucket meant to be private, and no public access block | **Security, flagged by Trivy** (AWS-0092 HIGH, plus 0086/0087/0091/0093/0094) | Every asset world-readable. The inline `acl` is also deprecated, and S3 rejects it at **apply** because new buckets default to `BucketOwnerEnforced` | Remove the ACL; `BucketOwnerEnforced`; public access block (4 × true); TLS-only bucket policy | `25539f9` |
| B5 | No encryption with a customer managed key | Trivy AWS-0132 (HIGH) | No key-level access control or audit trail for asset reads | SSE-KMS with a dedicated CMK (rotation on) + S3 bucket keys | `b3f5ced` |
| B6 | No versioning | Trivy AWS-0090 (MEDIUM) | An overwritten or deleted asset is unrecoverable | Versioning + lifecycle (non-current expiry, abort stale multipart uploads) | `b3f5ced` |
| B7 | No access logging | Trivy AWS-0089 (LOW) | No record of who read or changed what | Server access logs to the environment log bucket | `b3f5ced` |
| B8 | No TLS enforcement on the bucket | Hardening (not a Trivy rule) | Plain-HTTP access possible; conflicts with "HTTPS everywhere" | Bucket policy denies `aws:SecureTransport = false` and `s3:TlsVersion < 1.2` | `25539f9` |
| B9 | No `required_version` / `required_providers` | Reproducibility | Any provider version could be used, including ones that change `aws_s3_bucket` semantics | Terraform `>= 1.10`, aws `>= 6.0, < 7.0` | `d13f176` |
| B10 | No outputs | Usability | The module could not be consumed (the ServiceAccount annotation needs the role ARN) | Outputs incl. `service_account_annotations` | `d13f176` |
| B11 | No input descriptions, validation or tags; unnamed inline policy | Hygiene | Bad input surfaces late as an AWS API error; the policy gets a random name | Validation for every input, `tags` input, stable policy name `assets-read` | `d13f176` |

The brief names three categories — plan failure, silent misconfiguration, Trivy
finding. B1 and B2 are both plan failures (Terraform reports both errors in the
same run), B3 is the silent one, and B4 is the scanner finding. B3 is *also* a
Trivy finding, but it only shows up after B1 is fixed (see next section).

## A note on scan order: the plan bug hid a security finding

Trivy on the **original** module reports 9 findings, all on the bucket. It does
**not** report the `s3:*` / `*` policy (B3):

```
$ trivy config modules/assets          # original code (2fd0aff)
Failures: 9 (LOW: 2, MEDIUM: 1, HIGH: 6)   -> AWS-0086/0087/0089/0090/0091/0092/0093/0094/0132
```

The policy's `role` points to an undeclared resource (B1). Trivy cannot attach
the policy to a role, so its IAM checks never evaluate it. After the one-line
fix in `a12c008`, the same scan reports a 10th finding:

```
AWS-0345 (HIGH): IAM role uses a policy that allows 's3:*' action
```

Lesson applied in CI: run `terraform validate` **before** the IaC scanner and
fail the pipeline on validate errors. A scanner pass on code that does not
validate tells you nothing.
Evidence: [`02-trivy-original.txt`](part1-evidence/02-trivy-original.txt) →
[`03-trivy-after-reference-fix.txt`](part1-evidence/03-trivy-after-reference-fix.txt).

## Details

### B1 — undeclared resource `aws_iam_role.reader` (plan fails)

```hcl
resource "aws_iam_role_policy" "assets_read" {
  role = aws_iam_role.reader.id          # ← no such resource
```

* **Caused:** `terraform validate` and `plan` fail:
  `A managed resource "aws_iam_role" "reader" has not been declared in the root module.`
  (see [`01-validate-original.txt`](part1-evidence/01-validate-original.txt)).
* **Fix:** `role = aws_iam_role.assets_reader.id`. For `aws_iam_role`, `id` *is*
  the role name, which is what `aws_iam_role_policy.role` expects.

### B2 — missing IRSA trust policy `data.aws_iam_policy_document.irsa` (plan fails)

* **Caused:** the second `Reference to undeclared resource` error. Even with the
  reference fixed, no trust relationship exists, so no pod could ever assume the role.
* **Fix** (`iam.tf`): a web-identity trust policy for the cluster's OIDC provider:

  ```hcl
  actions    = ["sts:AssumeRoleWithWebIdentity"]
  principals = Federated: var.oidc_provider_arn
  condition  StringEquals "<issuer>:sub" = "system:serviceaccount:<namespace>:<name>"
  condition  StringEquals "<issuer>:aud" = "sts.amazonaws.com"
  ```

  * `sub` pins the role to **one** ServiceAccount. Without it, any pod in the
    cluster (any namespace, any SA) could assume the role. That would be a
    plausible but wrong "fix" for B2, and it would itself be a silent
    misconfiguration.
  * `aud` rejects tokens minted for other audiences.
  * `StringEquals`, not `StringLike`: no wildcards in the subject.
  * The issuer prefix is derived from the provider ARN, so callers pass one
    input and the ARN and condition keys can never disagree.

### B3 — `s3:*` on `*` for a "reader" (silent misconfiguration)

* **Caused:** the role named *reader* could `PutObject`, `DeleteObject`,
  `DeleteBucket`, `PutBucketPolicy` and `PutBucketAcl` on **all** buckets in the
  account, including the Terraform state bucket. Nothing fails at plan or apply,
  so it ships unnoticed. A single compromised checkout pod would become an
  account-wide data-exfiltration and data-destruction foothold.
* **Fix:** a policy document scoped to this bucket and its key:

  | Statement | Action | Resource |
  |---|---|---|
  | ListAssetsBucket | `s3:ListBucket` | `arn:aws:s3:::<bucket>` |
  | ReadAssetObjects | `s3:GetObject` | `arn:aws:s3:::<bucket>/*` |
  | DecryptAssetObjects | `kms:Decrypt` | the bucket's CMK (needed because objects are SSE-KMS) |

### B4 — public-read ACL on a private bucket (security / Trivy)

* **Caused:**
  1. All objects readable by anyone on the internet (AWS-0092 HIGH). Without a
     public access block, nothing prevents future public ACLs or policies either
     (AWS-0086/0087/0091/0093/0094).
  2. `acl` on `aws_s3_bucket` is deprecated in provider v6
     (`Warning: Argument is deprecated`). The provider sends the canned ACL in
     the `CreateBucket` call. Since April 2023 new buckets default to
     `ObjectOwnership = BucketOwnerEnforced` (ACLs disabled) with Block Public
     Access on, so S3 rejects the call. The original code passes `plan` and
     then fails on `apply` (`InvalidBucketAclWithObjectOwnership`).
* **Fix:** remove the ACL and make "private" structural rather than a default:
  * `aws_s3_bucket_ownership_controls`: `BucketOwnerEnforced` (ACLs disabled; IAM is the only access path);
  * `aws_s3_bucket_public_access_block`: all four flags `true`;
  * bucket policy: deny non-TLS requests and TLS < 1.2 (B8). It `depends_on` the public access block.

### B5–B7 — encryption, versioning, logging (Trivy MEDIUM/HIGH/LOW)

* **SSE-KMS with a customer managed key** (`aws_kms_key`, rotation on, 30-day
  deletion window, alias `alias/<env>-assets`). Every decrypt goes through IAM
  and the key policy and is logged in CloudTrail. `bucket_key_enabled` cuts KMS
  request volume, and cost, by up to 99%.
* **Versioning** plus a lifecycle rule: non-current versions expire after
  `noncurrent_version_retention_days` (default 30), and incomplete multipart
  uploads are aborted after 7 days, so versioning does not grow storage cost
  without bound.
* **Server access logging** to the environment log bucket
  (`access_log_bucket_name`, prefix `s3-access/<bucket>/`). The log bucket itself
  is created in `envs/*`.

### B9–B11 — module hygiene

* `versions.tf`: Terraform `>= 1.10`, `hashicorp/aws >= 6.0, < 7.0`. Exact
  versions are pinned by the root modules' lock files.
* Inputs have descriptions and validation: S3 naming without dots (dots break
  virtual-hosted TLS), `env` format, OIDC provider ARN format, DNS-1123
  namespace and SA names.
* `tags` input merged with the provider's `default_tags`.
* Outputs: `bucket_name`, `bucket_arn`, `kms_key_arn`, `reader_role_arn`,
  `reader_role_name`, `service_account_annotations`.
* The inline policy has a stable name (`assets-read`) instead of a generated one.

## Verification

| Check | Original (`2fd0aff`) | Fixed (`d13f176`) |
|---|---|---|
| `terraform validate` | ✗ 2 errors, 1 deprecation warning | ✓ valid, no warnings |
| `trivy config modules/assets` | ✗ 9 findings (10 once B1 is fixed) | ✓ 0 findings |
| `tflint --recursive` (aws ruleset) | — | ✓ no issues |
| `terraform plan` (examples/basic) | ✗ cannot run | ✓ `Plan: 12 to add, 0 to change, 0 to destroy` |

Reproduce from the repo root:

```bash
terraform -chdir=modules/assets/examples/basic init
terraform -chdir=modules/assets/examples/basic plan          # needs AWS credentials (read-only)
trivy config modules/assets
tflint --init && tflint --recursive
```

Full plan: [`05-plan-fixed-module.txt`](part1-evidence/05-plan-fixed-module.txt). Excerpt, the IRSA trust policy as planned:

```
  # module.assets.aws_iam_role.assets_reader will be created
  + resource "aws_iam_role" "assets_reader" {
      + assume_role_policy    = jsonencode(
            {
              + Statement = [
                  + {
                      + Action    = "sts:AssumeRoleWithWebIdentity"
                      + Condition = {
                          + StringEquals = {
                              + "oidc.eks.eu-north-1.amazonaws.com/id/EXAMPLED539D4633E53DE1B71EXAMPLE:aud" = "sts.amazonaws.com"
                              + "oidc.eks.eu-north-1.amazonaws.com/id/EXAMPLED539D4633E53DE1B71EXAMPLE:sub" = "system:serviceaccount:checkout:checkout"
                            }
                        }
                      + Effect    = "Allow"
                      + Principal = {
                          + Federated = "arn:aws:iam::111122223333:oidc-provider/oidc.eks.eu-north-1.amazonaws.com/id/EXAMPLED539D4633E53DE1B71EXAMPLE"
                        }
...
Plan: 12 to add, 0 to change, 0 to destroy.
```

The example uses AWS's documentation account ID (`111122223333`) for the OIDC
provider ARN. `plan` does not require the provider to exist.

## Follow-ups (not done, deliberately)

* **Role name uniqueness.** `<env>-assets-reader` is unique per account and
  environment. Two clusters of the same environment in one account (for example
  a DR region) would collide, because IAM is global. If that becomes real, add
  a region or cluster qualifier.
* **Permissions boundary.** In an organisation with delegated IAM, attach a
  boundary to workload roles. There is none here.
* **KMS key policy.** The key uses the default policy (account root plus IAM
  policies). A stricter policy listing key administrators and users explicitly
  is the next step once those principals exist.
