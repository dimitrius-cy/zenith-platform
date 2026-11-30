# Thin root: backend, providers, tags and one call to modules/platform.
# envs/staging/main.tf is identical; the environments differ only in terraform.tfvars.

locals {
  tags = {
    Project     = "zenith"
    Environment = var.env
    ManagedBy   = "terraform"
    Stack       = "envs/${var.env}"
    Repository  = "github.com/${var.github_repository}"
  }
}

module "platform" {
  source = "../../modules/platform"

  env                        = var.env
  aws_account_id             = var.aws_account_id
  github_repository          = var.github_repository
  github_oidc_subject_prefix = var.github_oidc_subject_prefix
  github_environment         = var.github_environment
  ecr_repository_name        = var.ecr_repository_name

  vpc_cidr           = var.vpc_cidr
  az_count           = var.az_count
  single_nat_gateway = var.single_nat_gateway

  kubernetes_version           = var.kubernetes_version
  system_node_group            = var.system_node_group
  cluster_admin_principal_arns = var.cluster_admin_principal_arns
  cluster_admin_cidrs          = var.cluster_admin_cidrs
  control_plane_log_types      = var.control_plane_log_types
  log_retention_days           = var.log_retention_days

  cloudflare_zone_id     = var.cloudflare_zone_id
  cloudflare_zone_name   = var.cloudflare_zone_name
  origin_hostnames       = var.origin_hostnames
  manage_cloudflare_zone = var.manage_cloudflare_zone
  waf_managed_rulesets   = var.waf_managed_rulesets
  waf_excluded_hostnames = var.waf_excluded_hostnames
  checkout_rate_limit    = var.checkout_rate_limit
  saas                   = var.saas

  daily_budget_usd    = var.daily_budget_usd
  budget_alert_emails = var.budget_alert_emails

  postgres = var.postgres
}
