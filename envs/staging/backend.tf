# State lives in the bucket created by bootstrap/, one key per environment.
# use_lockfile: native S3 lock object (Terraform >= 1.10), no DynamoDB table.
terraform {
  backend "s3" {
    bucket       = "zenith-tfstate-953483531335"
    key          = "envs/staging/terraform.tfstate"
    region       = "eu-north-1"
    encrypt      = true
    use_lockfile = true
  }
}
