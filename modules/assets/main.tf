# modules/assets/main.tf — CONTAINS BUGS. Fix before extending.
resource "aws_s3_bucket" "assets" {
  bucket = var.bucket_name
  acl    = "public-read"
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
}

resource "aws_iam_role_policy" "assets_read" {
  name   = "assets-read"
  role   = aws_iam_role.assets_reader.id # for aws_iam_role, id == role name (what this argument expects)
  policy = data.aws_iam_policy_document.assets_read.json
}

variable "bucket_name" { type = string }
variable "env" { type = string }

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
