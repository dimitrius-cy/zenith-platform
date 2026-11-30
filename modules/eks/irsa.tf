# IRSA roles for the platform controllers. Each role trusts exactly one
# namespace:serviceaccount on this cluster's OIDC provider.

module "vpc_cni_irsa" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts"
  version = "6.11.3"

  name            = "${var.name}-vpc-cni"
  use_name_prefix = false

  attach_vpc_cni_policy = true
  vpc_cni_enable_ipv4   = true

  oidc_providers = {
    this = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["kube-system:aws-node"]
    }
  }

  tags = var.tags
}

module "lb_controller_irsa" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts"
  version = "6.11.3"

  name            = "${var.name}-aws-load-balancer-controller"
  use_name_prefix = false

  # AWS's published policy for the controller (ELB, target groups, security groups for the ALB).
  attach_load_balancer_controller_policy = true

  oidc_providers = {
    this = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["kube-system:aws-load-balancer-controller"]
    }
  }

  tags = var.tags
}

# External Secrets Operator: reads this environment's secrets from AWS Secrets
# Manager and writes them as Kubernetes Secrets. Written by hand rather than with
# the module's attach_external_secrets_policy, which also grants
# secretsmanager:ListSecrets on "*".
data "aws_iam_policy_document" "external_secrets" {
  statement {
    sid = "ReadEnvironmentSecrets"
    actions = [
      "secretsmanager:DescribeSecret",
      "secretsmanager:GetSecretValue",
    ]
    resources = var.external_secrets_secret_arns
  }

  statement {
    sid       = "DecryptEnvironmentSecrets"
    actions   = ["kms:Decrypt"]
    resources = var.external_secrets_kms_key_arns
  }
}

resource "aws_iam_policy" "external_secrets" {
  name   = "${var.name}-external-secrets"
  policy = data.aws_iam_policy_document.external_secrets.json
  tags   = var.tags
}

module "external_secrets_irsa" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts"
  version = "6.11.3"

  name            = "${var.name}-external-secrets"
  use_name_prefix = false

  policies = {
    read = aws_iam_policy.external_secrets.arn
  }

  oidc_providers = {
    this = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["external-secrets:external-secrets"]
    }
  }

  tags = var.tags
}
