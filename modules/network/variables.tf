variable "name" {
  description = "VPC name, e.g. zenith-prod."
  type        = string
}

variable "cidr" {
  description = "VPC CIDR. Must not overlap with any other environment, so peering or Transit Gateway stays possible."
  type        = string

  validation {
    condition     = can(cidrnetmask(var.cidr)) && endswith(var.cidr, "/16")
    error_message = "cidr must be a valid /16 (the subnet maths in this module assumes /16)."
  }
}

variable "az_count" {
  description = "Number of availability zones (2 or 3)."
  type        = number

  validation {
    condition     = var.az_count >= 2 && var.az_count <= 3
    error_message = "az_count must be 2 or 3."
  }
}

variable "single_nat_gateway" {
  description = "true = one shared NAT gateway (cheaper, AZ-dependent). false = one per AZ (HA)."
  type        = bool
}

variable "cluster_name" {
  description = "EKS cluster name, used for the karpenter.sh/discovery subnet tag."
  type        = string
}

variable "flow_log_bucket_arn" {
  description = "ARN of the S3 bucket that receives VPC flow logs."
  type        = string
}

variable "tags" {
  description = "Tags added to every resource (merged with provider default_tags)."
  type        = map(string)
  default     = {}
}
