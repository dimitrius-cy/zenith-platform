# Remote state for the bootstrap stack itself, stored in the bucket this stack
# creates. First run uses local state and migrates afterwards (README, "Bootstrap").
#
# use_lockfile = native S3 locking (Terraform >= 1.10), so no DynamoDB table.
terraform {
  backend "s3" {
    bucket       = "zenith-tfstate-953483531335"
    key          = "bootstrap/terraform.tfstate"
    region       = "eu-north-1"
    encrypt      = true
    use_lockfile = true
  }
}
