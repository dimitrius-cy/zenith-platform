output "state_bucket" {
  description = "Backend bucket for envs/staging and envs/prod."
  value       = aws_s3_bucket.state.id
}

output "github_oidc_provider_arn" {
  description = "Referenced by the per-environment deploy roles (envs/*)."
  value       = aws_iam_openid_connect_provider.github.arn
}

output "ecr_repository_url" {
  description = "Image repository; GitHub variable ECR_REPOSITORY is the part after the registry host."
  value       = aws_ecr_repository.checkout.repository_url
}

output "ecr_repository_arn" {
  value = aws_ecr_repository.checkout.arn
}

output "ci_publish_role_arn" {
  description = "GitHub repository variable AWS_PUBLISH_ROLE_ARN."
  value       = aws_iam_role.ci_publish.arn
}
