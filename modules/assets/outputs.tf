output "bucket_name" {
  description = "Name of the private assets bucket."
  value       = aws_s3_bucket.assets.id
}

output "bucket_arn" {
  description = "ARN of the private assets bucket."
  value       = aws_s3_bucket.assets.arn
}

output "kms_key_arn" {
  description = "ARN of the customer managed KMS key encrypting the bucket."
  value       = aws_kms_key.assets.arn
}

output "reader_role_arn" {
  description = "ARN of the IRSA role that can read the bucket."
  value       = aws_iam_role.assets_reader.arn
}

output "reader_role_name" {
  description = "Name of the IRSA reader role."
  value       = aws_iam_role.assets_reader.name
}

output "service_account_annotations" {
  description = "Annotations for the Kubernetes ServiceAccount so its pods assume the reader role."
  value = {
    "eks.amazonaws.com/role-arn" = aws_iam_role.assets_reader.arn
  }
}
