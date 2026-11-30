# Descriptions and validation live in modules/platform; these are pass-through.

variable "env" {
  type = string
}

variable "aws_region" {
  type = string
}

variable "aws_account_id" {
  type = string
}

variable "github_repository" {
  type = string
}

variable "github_oidc_subject_prefix" {
  type = string
}

variable "github_environment" {
  type = string
}

variable "ecr_repository_name" {
  type = string
}

variable "vpc_cidr" {
  type = string
}

variable "az_count" {
  type = number
}

variable "single_nat_gateway" {
  type = bool
}

variable "kubernetes_version" {
  type = string
}

variable "system_node_group" {
  type = object({
    instance_types = list(string)
    capacity_type  = string
    min_size       = number
    max_size       = number
    desired_size   = number
  })
}

variable "cluster_admin_principal_arns" {
  type = map(string)
}

variable "cluster_admin_cidrs" {
  type = list(string)
}

variable "control_plane_log_types" {
  type = list(string)
}

variable "log_retention_days" {
  type = number
}

variable "cloudflare_zone_id" {
  type = string
}

variable "cloudflare_zone_name" {
  type = string
}

variable "origin_hostnames" {
  type = list(string)
}

variable "manage_cloudflare_zone" {
  type = bool
}

variable "waf_managed_rulesets" {
  type = list(object({
    id   = string
    name = string
  }))
  default = []
}

variable "waf_excluded_hostnames" {
  type    = list(string)
  default = []
}

variable "checkout_rate_limit" {
  type = object({
    path                = string
    period              = number
    requests_per_period = number
    mitigation_timeout  = number
  })
  default = null
}

variable "saas" {
  type = object({
    fallback_origin    = string
    cname_target       = string
    merchant_hostnames = list(string)
  })
  default = null
}

variable "daily_budget_usd" {
  type = number
}

variable "budget_alert_emails" {
  description = "Not committed: export TF_VAR_budget_alert_emails='[\"oncall@example.com\"]'."
  type        = list(string)
  default     = []
}

variable "postgres" {
  description = "STUB (see modules/platform): external Postgres connection settings."
  type = object({
    host     = string
    port     = number
    database = string
    sslmode  = string
  })
}
