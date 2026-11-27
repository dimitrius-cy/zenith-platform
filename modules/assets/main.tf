# modules/assets/main.tf — CONTAINS BUGS. Fix before extending.
# The bucket is PRIVATE. The original `acl = "public-read"` exposed every object
# to the internet (Trivy AWS-0092) and is also a deprecated argument: buckets
# created since April 2023 default to ObjectOwnership=BucketOwnerEnforced, so
# the ACL call fails at *apply* time (AccessControlListNotSupported) even
# though plan is green. Access is granted only through IAM (IRSA role below).
resource "aws_s3_bucket" "assets" {
  bucket = var.bucket_name
}

# ACLs disabled entirely: the bucket owner owns every object, IAM is the only
# authorisation path.
resource "aws_s3_bucket_ownership_controls" "assets" {
  bucket = aws_s3_bucket.assets.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# Defence in depth: even a future mistake (public ACL or public bucket policy)
# cannot make the bucket public.
resource "aws_s3_bucket_public_access_block" "assets" {
  bucket = aws_s3_bucket.assets.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# HTTPS-only access (and TLS >= 1.2) for every principal.
data "aws_iam_policy_document" "bucket" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.assets.arn, "${aws_s3_bucket.assets.arn}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }

  statement {
    sid       = "DenyOutdatedTls"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.assets.arn, "${aws_s3_bucket.assets.arn}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "NumericLessThan"
      variable = "s3:TlsVersion"
      values   = ["1.2"]
    }
  }
}

resource "aws_s3_bucket_policy" "assets" {
  bucket = aws_s3_bucket.assets.id
  policy = data.aws_iam_policy_document.bucket.json

  # Apply the public access block first so the policy is evaluated against it.
  depends_on = [aws_s3_bucket_public_access_block.assets]
}

# Encryption at rest with a customer managed key (Trivy AWS-0132): key usage is
# auditable in CloudTrail, access is controlled by IAM + key policy, and the
# key is rotated yearly. Bucket keys cut KMS request volume (and cost) ~99%.
resource "aws_kms_key" "assets" {
  description             = "${var.env} assets bucket (SSE-KMS)"
  enable_key_rotation     = true
  deletion_window_in_days = 30
}

resource "aws_kms_alias" "assets" {
  name          = "alias/${var.env}-assets"
  target_key_id = aws_kms_key.assets.key_id
}

resource "aws_s3_bucket_server_side_encryption_configuration" "assets" {
  bucket = aws_s3_bucket.assets.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.assets.arn
    }
    bucket_key_enabled = true
  }
}

# Versioning (Trivy AWS-0090): an overwritten or deleted asset can be restored.
resource "aws_s3_bucket_versioning" "assets" {
  bucket = aws_s3_bucket.assets.id

  versioning_configuration {
    status = "Enabled"
  }
}

# Keep versioning affordable: old versions expire, abandoned uploads are purged.
resource "aws_s3_bucket_lifecycle_configuration" "assets" {
  bucket = aws_s3_bucket.assets.id

  rule {
    id     = "expire-noncurrent-versions"
    status = "Enabled"

    filter {}

    noncurrent_version_expiration {
      noncurrent_days = var.noncurrent_version_retention_days
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  depends_on = [aws_s3_bucket_versioning.assets]
}

# Server access logging (Trivy AWS-0089) into the environment's log bucket.
resource "aws_s3_bucket_logging" "assets" {
  bucket        = aws_s3_bucket.assets.id
  target_bucket = var.access_log_bucket_name
  target_prefix = "s3-access/${var.bucket_name}/"
}

# IRSA trust policy: only ONE Kubernetes service account in ONE cluster may assume
# the role. Both conditions matter:
#   :sub - without it ANY service account in the cluster could take the role;
#   :aud - pins the token audience to STS (tokens minted for other audiences
#          are rejected).
locals {
  # "arn:aws:iam::<acct>:oidc-provider/oidc.eks.<region>.amazonaws.com/id/<ID>"
  #   -> "oidc.eks.<region>.amazonaws.com/id/<ID>" (the IAM condition-key prefix)
  oidc_issuer = element(split("oidc-provider/", var.oidc_provider_arn), 1)
}

data "aws_iam_policy_document" "irsa" {
  statement {
    sid     = "AllowServiceAccountWebIdentity"
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [var.oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_issuer}:sub"
      values   = ["system:serviceaccount:${var.service_account_namespace}:${var.service_account_name}"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_issuer}:aud"
      values   = ["sts.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "assets_reader" {
  name               = "${var.env}-assets-reader"
  assume_role_policy = data.aws_iam_policy_document.irsa.json
}

# Least privilege: a *reader* gets read access to *this* bucket only.
# The original policy (Action "s3:*", Resource "*") let the workload write,
# delete, re-ACL and change policies on every bucket in the account - including
# the Terraform state bucket - while plan/apply stayed green.
data "aws_iam_policy_document" "assets_read" {
  statement {
    sid       = "ListAssetsBucket"
    effect    = "Allow"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.assets.arn]
  }

  statement {
    sid       = "ReadAssetObjects"
    effect    = "Allow"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.assets.arn}/*"]
  }

  # Objects are SSE-KMS encrypted: GetObject needs Decrypt on this key only.
  statement {
    sid       = "DecryptAssetObjects"
    effect    = "Allow"
    actions   = ["kms:Decrypt"]
    resources = [aws_kms_key.assets.arn]
  }
}

resource "aws_iam_role_policy" "assets_read" {
  name   = "assets-read"
  role   = aws_iam_role.assets_reader.id # for aws_iam_role, id == role name (what this argument expects)
  policy = data.aws_iam_policy_document.assets_read.json
}

variable "bucket_name" { type = string }
variable "env" { type = string }

variable "access_log_bucket_name" {
  description = "Existing bucket that receives S3 server access logs for the assets bucket."
  type        = string
}

variable "noncurrent_version_retention_days" {
  description = "Days to keep non-current object versions before they expire."
  type        = number
  default     = 30
}

variable "oidc_provider_arn" {
  description = "ARN of the EKS cluster's IAM OIDC provider (IRSA)."
  type        = string

  validation {
    condition     = can(regex("^arn:aws[a-zA-Z-]*:iam::[0-9]{12}:oidc-provider/.+$", var.oidc_provider_arn))
    error_message = "Must be an IAM OIDC provider ARN (arn:aws:iam::<account>:oidc-provider/<issuer>)."
  }
}

variable "service_account_namespace" {
  description = "Namespace of the Kubernetes service account allowed to assume the reader role."
  type        = string
}

variable "service_account_name" {
  description = "Name of the Kubernetes service account allowed to assume the reader role."
  type        = string
}
