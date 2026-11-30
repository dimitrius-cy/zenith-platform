# --- Identity of the environment ------------------------------------------------

variable "env" {
  description = "Environment name: prod | staging."
  type        = string

  validation {
    condition     = contains(["prod", "staging"], var.env)
    error_message = "env must be prod or staging."
  }
}

variable "aws_account_id" {
  type = string
}

variable "github_repository" {
  description = "owner/name; the deploy role trusts this repository only."
  type        = string
}

variable "github_oidc_subject_prefix" {
  description = "Start of the repository's GitHub OIDC `sub` claim (bootstrap/variables.tf explains the immutable format)."
  type        = string
}

variable "github_environment" {
  description = "GitHub environment whose (approved) jobs may assume the deploy role."
  type        = string
}

variable "ecr_repository_name" {
  description = "Shared ECR repository created by bootstrap/."
  type        = string
}

# --- Network ---------------------------------------------------------------------

variable "vpc_cidr" {
  type = string
}

variable "az_count" {
  type = number
}

variable "single_nat_gateway" {
  type = bool
}

# --- EKS -------------------------------------------------------------------------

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
  description = "CIDRs allowed to reach the EKS public endpoint (admin VPN egress). Empty = private endpoint only."
  type        = list(string)
}

variable "control_plane_log_types" {
  type = list(string)
}

variable "log_retention_days" {
  description = "Retention for control plane logs and the environment log bucket."
  type        = number
}

# --- Edge (Cloudflare) -------------------------------------------------------------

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

# --- Cost ----------------------------------------------------------------------------

variable "daily_budget_usd" {
  type = number
}

variable "budget_alert_emails" {
  type    = list(string)
  default = []
}

# --- Postgres (stub) -----------------------------------------------------------------

variable "postgres" {
  description = <<-EOT
    STUB: connection settings of the external Postgres used by checkout.
    Nothing is provisioned (out of scope). Credentials are in Secrets Manager
    (zenith/<env>/checkout/postgres) and reach the pod via External Secrets;
    these non-secret settings reach it via the gitops overlay.
  EOT
  type = object({
    host     = string
    port     = number
    database = string
    sslmode  = string
  })

  validation {
    condition     = contains(["require", "verify-ca", "verify-full"], var.postgres.sslmode)
    error_message = "Postgres connections must use TLS (sslmode require/verify-ca/verify-full)."
  }
}
