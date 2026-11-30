variable "name" {
  description = "Cluster name, also the prefix of every IAM role (e.g. zenith-prod)."
  type        = string
}

variable "kubernetes_version" {
  description = "EKS Kubernetes minor version."
  type        = string
}

variable "vpc_id" {
  type = string
}

variable "private_subnet_ids" {
  description = "Subnets for the control plane ENIs and the system node group."
  type        = list(string)
}

variable "endpoint_public_access" {
  description = "Expose the IAM-authenticated API endpoint publicly (restricted to endpoint_public_access_cidrs)."
  type        = bool
}

variable "endpoint_public_access_cidrs" {
  description = "CIDRs allowed to reach the public API endpoint (still IAM-authenticated)."
  type        = list(string)
}

variable "deletion_protection" {
  description = "Block cluster deletion until explicitly disabled (prod)."
  type        = bool
}

variable "control_plane_log_types" {
  description = "Control plane log types sent to CloudWatch."
  type        = list(string)
}

variable "control_plane_log_retention_days" {
  type = number
}

variable "system_node_group" {
  description = "Size of the managed node group that runs platform controllers."
  type = object({
    instance_types = list(string)
    capacity_type  = string
    min_size       = number
    max_size       = number
    desired_size   = number
  })

  validation {
    condition     = contains(["ON_DEMAND", "SPOT"], var.system_node_group.capacity_type)
    error_message = "capacity_type must be ON_DEMAND or SPOT."
  }

  validation {
    condition     = var.system_node_group.min_size >= 2
    error_message = "Run at least 2 system nodes: Karpenter and CoreDNS must survive one node loss."
  }
}

variable "admin_principal_arns" {
  description = "IAM principals with cluster-admin, keyed by a short name."
  type        = map(string)
}

variable "external_secrets_secret_arns" {
  description = "Secrets Manager ARNs (wildcards allowed) External Secrets may read."
  type        = list(string)
}

variable "external_secrets_kms_key_arns" {
  description = "KMS keys that encrypt those secrets."
  type        = list(string)
}

variable "tags" {
  type    = map(string)
  default = {}
}
