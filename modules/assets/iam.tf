# --- IRSA role: read-only access to the assets bucket ----------------------
#
# Trust: only ONE Kubernetes service account in ONE cluster may assume the
# role. Both conditions matter:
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
  name                 = "${var.env}-assets-reader"
  description          = "IRSA: ${var.service_account_namespace}/${var.service_account_name} reads s3://${var.bucket_name}"
  assume_role_policy   = data.aws_iam_policy_document.irsa.json
  max_session_duration = 3600

  tags = var.tags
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
