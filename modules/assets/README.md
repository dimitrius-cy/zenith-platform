# Module `assets`

Private, encrypted S3 bucket for merchant assets plus the IRSA role that lets
exactly one Kubernetes service account read it.

Fixed version of the module received with the assessment — what was wrong and
why each change was made: [`docs/part1-terraform-module-bugs.md`](../../docs/part1-terraform-module-bugs.md).

## What it creates

| Resource | Notes |
|---|---|
| `aws_s3_bucket` | ACLs disabled (`BucketOwnerEnforced`), public access fully blocked |
| bucket policy | denies non-TLS requests and TLS < 1.2 |
| `aws_kms_key` + alias | SSE-KMS customer managed key, yearly rotation, S3 bucket keys on |
| versioning + lifecycle | non-current versions expire (default 30 d), stale multipart uploads aborted |
| access logging | to an existing log bucket (`access_log_bucket_name`) |
| `aws_iam_role` (IRSA) | trust pinned to `system:serviceaccount:<ns>:<sa>` and `aud = sts.amazonaws.com` |
| inline policy | `s3:ListBucket` (bucket), `s3:GetObject` (objects), `kms:Decrypt` (this key) |

## Usage

```hcl
module "assets" {
  source = "../../modules/assets"

  env                       = "prod"
  bucket_name               = "zenith-prod-assets-<suffix>"
  access_log_bucket_name    = module.logs.bucket_name
  oidc_provider_arn         = module.eks.oidc_provider_arn
  service_account_namespace = "checkout"
  service_account_name      = "checkout"
}
```

Annotate the ServiceAccount with `module.assets.service_account_annotations`
(`eks.amazonaws.com/role-arn`).

## Inputs

| Name | Type | Default | Description |
|---|---|---|---|
| `env` | string | — | Environment name, used in resource names |
| `bucket_name` | string | — | Globally unique bucket name (no dots) |
| `access_log_bucket_name` | string | — | Existing bucket for S3 server access logs |
| `noncurrent_version_retention_days` | number | `30` | Retention of non-current versions |
| `oidc_provider_arn` | string | — | EKS cluster IAM OIDC provider ARN |
| `service_account_namespace` | string | — | Namespace of the allowed ServiceAccount |
| `service_account_name` | string | — | Name of the allowed ServiceAccount |
| `tags` | map(string) | `{}` | Extra tags (merged with provider `default_tags`) |

## Outputs

`bucket_name`, `bucket_arn`, `kms_key_arn`, `reader_role_arn`, `reader_role_name`,
`service_account_annotations`.
