terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.74"
    }
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 5.29"
    }
  }
}

provider "aws" {
  region              = var.aws_region
  allowed_account_ids = [var.aws_account_id]

  # Every taggable resource carries these; Environment drives the cost
  # allocation report and the daily budget filter (modules/budget).
  default_tags {
    tags = local.tags
  }
}

# Token comes from the CLOUDFLARE_API_TOKEN environment variable, never from a file.
provider "cloudflare" {}
