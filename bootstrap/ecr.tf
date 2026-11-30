# One ECR repository shared by staging and prod: CI builds an image once and
# promotes the same digest through both environments (README, Key Decisions).

# KMS with the AWS managed key (aws/ecr) instead of a customer managed key:
# images are not secret (no credentials baked in, Trivy-scanned), and a CMK
# adds $1/month without changing who can pull (IAM decides that).
# trivy:ignore:AWS-0033
resource "aws_ecr_repository" "checkout" {
  name = var.ecr_repository_name

  # A tag can never be moved to a different image. "sha-<commit>" and the semver
  # tag always mean exactly one digest, and a compromised CI run cannot
  # overwrite an image prod is already running.
  image_tag_mutability = "IMMUTABLE"

  # Basic scanning (free) as a second opinion after the Trivy gate in CI.
  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "KMS"
  }
}

resource "aws_ecr_lifecycle_policy" "checkout" {
  repository = aws_ecr_repository.checkout.name

  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Drop untagged layers/manifests left by failed or superseded pushes"
        selection = {
          tagStatus   = "untagged"
          countType   = "sinceImagePushed"
          countUnit   = "days"
          countNumber = 7
        }
        action = { type = "expire" }
      },
      {
        rulePriority = 2
        description  = "Keep the newest ${var.ecr_keep_images} tagged images (rollback window)"
        selection = {
          tagStatus   = "any"
          countType   = "imageCountMoreThan"
          countNumber = var.ecr_keep_images
        }
        action = { type = "expire" }
      },
    ]
  })
}
