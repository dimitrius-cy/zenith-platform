terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.74"
    }
  }
}

provider "aws" {
  region = var.aws_region

  # Refuse to run against any other account: bootstrap creates account-wide
  # identity (the GitHub OIDC provider), so a wrong profile must fail fast.
  allowed_account_ids = [var.aws_account_id]

  default_tags {
    tags = {
      Project    = "zenith"
      Stack      = "bootstrap"
      ManagedBy  = "terraform"
      Repository = "github.com/${var.github_repository}"
    }
  }
}
