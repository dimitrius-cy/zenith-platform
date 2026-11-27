# Private S3 bucket for merchant assets (themes, logos, static files) read by
# the checkout service through IRSA (see iam.tf). Fixed version of the module
# received with the assessment - bug report: docs/part1-terraform-module-bugs.md

# The bucket is PRIVATE. The original `acl = "public-read"` exposed every object
# to the internet (Trivy AWS-0092) and is also a deprecated argument: the
# provider sends it in CreateBucket, and buckets created since April 2023
# default to ObjectOwnership=BucketOwnerEnforced, so S3 rejects the call at
# *apply* time (InvalidBucketAclWithObjectOwnership) even though plan is green.
# Access is granted only through IAM (IRSA role in iam.tf).
resource "aws_s3_bucket" "assets" {
  bucket = var.bucket_name

  tags = var.tags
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

  tags = var.tags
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
