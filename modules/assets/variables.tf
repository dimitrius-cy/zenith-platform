variable "env" {
  description = "Environment name (e.g. staging, prod). Used in resource names."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,15}$", var.env))
    error_message = "env must be 2-16 characters: lowercase letters, digits or hyphens, starting with a letter."
  }
}

variable "bucket_name" {
  description = "Globally unique name of the private assets bucket."
  type        = string

  validation {
    # S3 naming rules, minus dots: dotted names break TLS for virtual-hosted-style URLs.
    condition     = can(regex("^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$", var.bucket_name))
    error_message = "bucket_name must be 3-63 characters of lowercase letters, digits or hyphens, starting and ending with a letter or digit."
  }
}

variable "access_log_bucket_name" {
  description = "Existing bucket that receives S3 server access logs for the assets bucket."
  type        = string
}

variable "noncurrent_version_retention_days" {
  description = "Days to keep non-current object versions before they expire."
  type        = number
  default     = 30

  validation {
    condition     = var.noncurrent_version_retention_days >= 1
    error_message = "noncurrent_version_retention_days must be at least 1."
  }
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

  validation {
    condition     = can(regex("^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$", var.service_account_namespace))
    error_message = "Must be a valid Kubernetes namespace name (DNS-1123 label)."
  }
}

variable "service_account_name" {
  description = "Name of the Kubernetes service account allowed to assume the reader role."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9]([-a-z0-9.]{0,251}[a-z0-9])?$", var.service_account_name))
    error_message = "Must be a valid Kubernetes object name (DNS-1123 subdomain)."
  }
}

variable "tags" {
  description = "Extra tags for taggable resources (merged with the provider's default_tags)."
  type        = map(string)
  default     = {}
}
