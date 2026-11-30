# GitHub Actions -> AWS without stored keys.
#
# A workflow job with `permissions: id-token: write` asks GitHub for a signed
# JWT. AWS STS checks the signature against this OIDC provider and the claims
# against the role's trust policy, then returns credentials valid for one hour.
# No AWS key is ever stored in GitHub, so there is nothing to leak or expire
# (Part 3, root cause B).

resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
  # thumbprint_list omitted: AWS validates GitHub's certificate against its own trusted CA store.
}

locals {
  github_oidc_host = "token.actions.githubusercontent.com"
}

# --- CI publish role: build job on main pushes the image to ECR ----------------

data "aws_iam_policy_document" "ci_publish_trust" {
  statement {
    sid     = "GitHubActionsMainBranchOnly"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }

    # Exact match, no wildcards: pull requests, forks, other branches and other
    # repositories get a different `sub` and are refused. The prefix carries the
    # owner and repository IDs (immutable subject), not just their names.
    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_host}:sub"
      values   = [for ref in var.publish_branches : "${var.github_oidc_subject_prefix}:ref:${ref}"]
    }
  }
}

resource "aws_iam_role" "ci_publish" {
  name                 = "zenith-gha-ecr-publish"
  description          = "GitHub Actions (${var.github_repository}, main): push the checkout image to ECR"
  assume_role_policy   = data.aws_iam_policy_document.ci_publish_trust.json
  max_session_duration = 3600
}

data "aws_iam_policy_document" "ci_publish" {
  # GetAuthorizationToken cannot be scoped to a repository (AWS API design).
  # The token alone grants nothing: every push/pull below is still checked per repository.
  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid = "PushPullCheckoutRepository"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:CompleteLayerUpload",
      "ecr:DescribeImages",
      "ecr:DescribeImageScanFindings",
      "ecr:GetDownloadUrlForLayer",
      "ecr:InitiateLayerUpload",
      "ecr:PutImage",
      "ecr:UploadLayerPart",
    ]
    resources = [aws_ecr_repository.checkout.arn]
  }
}

resource "aws_iam_role_policy" "ci_publish" {
  name   = "ecr-publish-checkout"
  role   = aws_iam_role.ci_publish.id
  policy = data.aws_iam_policy_document.ci_publish.json
}
