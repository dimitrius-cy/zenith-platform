variable "aws_region" {
  description = "Region for the state bucket and the shared ECR repository."
  type        = string
}

variable "aws_account_id" {
  description = "The only AWS account this stack may run against (provider allowed_account_ids)."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "aws_account_id must be a 12-digit AWS account ID."
  }
}

variable "github_repository" {
  description = "GitHub repository (owner/name) whose workflows may assume the CI role."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$", var.github_repository))
    error_message = "github_repository must look like owner/name."
  }
}

variable "state_bucket_name" {
  description = "S3 bucket holding Terraform state for bootstrap, staging and prod."
  type        = string
}

variable "ecr_repository_name" {
  description = "Shared ECR repository for the checkout service image (one artifact promoted staging -> prod)."
  type        = string
}

variable "ecr_keep_images" {
  description = "Number of tagged images kept in ECR; older ones expire. Must cover every digest prod may roll back to."
  type        = number
  default     = 200

  validation {
    condition     = var.ecr_keep_images >= 20
    error_message = "Keep at least 20 images so rollbacks always find their digest."
  }
}

variable "publish_branches" {
  description = "Git refs whose workflow runs may push images to ECR (GitHub OIDC sub = repo:<repo>:ref:<ref>)."
  type        = list(string)
  default     = ["refs/heads/main"]
}
