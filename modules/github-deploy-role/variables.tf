variable "name" {
  description = "IAM role name, e.g. zenith-prod-gha-deploy."
  type        = string
}

variable "github_repository" {
  description = "owner/name of the repository."
  type        = string
}

variable "github_oidc_subject_prefix" {
  description = "Start of the repository's GitHub OIDC `sub` claim, e.g. repo:owner@<owner_id>/name@<repo_id> (immutable subject)."
  type        = string
}

variable "github_environment" {
  description = "GitHub environment whose jobs may assume the role (staging | production)."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]*$", var.github_environment))
    error_message = "github_environment must be a lowercase GitHub environment name."
  }
}

variable "github_oidc_provider_arn" {
  description = "ARN of the account's token.actions.githubusercontent.com provider (bootstrap)."
  type        = string
}

variable "ecr_repository_arn" {
  description = "Shared ECR repository the deploy job verifies images in."
  type        = string
}


variable "tags" {
  type    = map(string)
  default = {}
}
