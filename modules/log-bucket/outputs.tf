output "bucket" {
  value = aws_s3_bucket.logs.id
}

output "arn" {
  value = aws_s3_bucket.logs.arn
}
