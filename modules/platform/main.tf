# One environment of the checkout platform. envs/prod and envs/staging call
# this module with different inputs only, so staging is prod at a smaller size
# rather than a separately maintained copy.

locals {
  name = "zenith-${var.env}"
}

# Account-level resources created once by bootstrap/.
data "aws_ecr_repository" "checkout" {
  name = var.ecr_repository_name
}

data "aws_iam_openid_connect_provider" "github" {
  url = "https://token.actions.githubusercontent.com"
}

module "logs" {
  source = "../log-bucket"

  bucket_name    = "${local.name}-logs-${var.aws_account_id}"
  retention_days = var.log_retention_days
  force_destroy  = var.env != "prod"
}

module "network" {
  source = "../network"

  name                = local.name
  cidr                = var.vpc_cidr
  az_count            = var.az_count
  single_nat_gateway  = var.single_nat_gateway
  cluster_name        = local.name
  flow_log_bucket_arn = module.logs.arn
}

module "secrets" {
  source = "../secrets"

  env = var.env
  secrets = {
    "checkout/postgres"             = "Postgres credentials for checkout (user, password); host in var.postgres"
    "checkout/sentry-dsn"           = "Sentry DSN for checkout error reporting"
    "platform/cloudflare-api-token" = "Cloudflare token for external-dns (Zone.DNS:Edit on ${var.cloudflare_zone_name})"
  }
}

module "eks" {
  source = "../eks"

  name               = local.name
  kubernetes_version = var.kubernetes_version
  vpc_id             = module.network.vpc_id
  private_subnet_ids = module.network.private_subnet_ids

  endpoint_public_access       = length(var.cluster_admin_cidrs) > 0
  endpoint_public_access_cidrs = var.cluster_admin_cidrs
  admin_principal_arns         = var.cluster_admin_principal_arns
  deletion_protection          = var.env == "prod"

  control_plane_log_types          = var.control_plane_log_types
  control_plane_log_retention_days = var.log_retention_days

  system_node_group = var.system_node_group

  external_secrets_secret_arns  = [module.secrets.secret_arn_pattern]
  external_secrets_kms_key_arns = [module.secrets.kms_key_arn]
}

# Part 1 module: private assets bucket + the checkout runtime IRSA role.
module "assets" {
  source = "../assets"

  env                    = var.env
  bucket_name            = "${local.name}-assets-${var.aws_account_id}"
  access_log_bucket_name = module.logs.bucket

  oidc_provider_arn         = module.eks.oidc_provider_arn
  service_account_namespace = "checkout"
  service_account_name      = "checkout"
}

module "deploy_role" {
  source = "../github-deploy-role"

  name                       = "${local.name}-gha-deploy"
  github_repository          = var.github_repository
  github_oidc_subject_prefix = var.github_oidc_subject_prefix
  github_environment         = var.github_environment
  github_oidc_provider_arn   = data.aws_iam_openid_connect_provider.github.arn
  ecr_repository_arn         = data.aws_ecr_repository.checkout.arn
}

module "edge" {
  source = "../edge"

  name             = local.name
  zone_id          = var.cloudflare_zone_id
  zone_name        = var.cloudflare_zone_name
  origin_hostnames = var.origin_hostnames
  vpc_id           = module.network.vpc_id
  vpc_cidr         = module.network.vpc_cidr

  manage_zone            = var.manage_cloudflare_zone
  waf_managed_rulesets   = var.waf_managed_rulesets
  waf_excluded_hostnames = var.waf_excluded_hostnames
  checkout_rate_limit    = var.checkout_rate_limit
  saas                   = var.saas
}

module "budget" {
  source = "../budget"

  name            = local.name
  env             = var.env
  daily_limit_usd = var.daily_budget_usd
  alert_emails    = var.budget_alert_emails
}
