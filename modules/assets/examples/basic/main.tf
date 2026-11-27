# Standalone root used to `terraform plan` the assets module in isolation
# (Part 1 evidence). Real consumers are envs/prod and envs/staging.
#
#   terraform -chdir=modules/assets/examples/basic init
#   terraform -chdir=modules/assets/examples/basic plan
#
# The OIDC provider ARN uses AWS's documentation account (111122223333):
# plan does not need the provider to exist, and no real IDs land in the repo.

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
  region = "eu-north-1"

  default_tags {
    tags = {
      Project     = "zenith"
      Environment = "example"
      ManagedBy   = "terraform"
    }
  }
}

module "assets" {
  source = "../.."

  env                    = "example"
  bucket_name            = "zenith-example-assets"
  access_log_bucket_name = "zenith-example-access-logs"

  oidc_provider_arn         = "arn:aws:iam::111122223333:oidc-provider/oidc.eks.eu-north-1.amazonaws.com/id/EXAMPLED539D4633E53DE1B71EXAMPLE"
  service_account_namespace = "checkout"
  service_account_name      = "checkout"
}

output "service_account_annotations" {
  value = module.assets.service_account_annotations
}
