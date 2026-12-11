output "state_bucket" {
  description = "S3 bucket for the environment stacks' remote state."
  value       = aws_s3_bucket.tfstate.bucket
}

output "ecr_repository_url" {
  description = "Registry URL that CI pushes images to."
  value       = aws_ecr_repository.app.repository_url
}

output "oidc_provider_arn" {
  description = "GitHub Actions OIDC provider, referenced by the deploy roles."
  value       = aws_iam_openid_connect_provider.github.arn
}
