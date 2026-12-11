output "instance_id" {
  description = "EC2 instance ID (the target of SSM deployments)."
  value       = aws_instance.app.id
}

output "public_ip" {
  description = "Public IPv4 address of the instance."
  value       = aws_instance.app.public_ip
}

output "app_url" {
  description = "Base URL of the application."
  value       = "http://${aws_instance.app.public_ip}:${var.app_port}"
}

output "log_group_name" {
  description = "CloudWatch log group receiving container logs."
  value       = aws_cloudwatch_log_group.app.name
}

output "deploy_role_arn" {
  description = "Role GitHub Actions assumes via OIDC (store as AWS_DEPLOY_ROLE_ARN)."
  value       = aws_iam_role.deploy.arn
}

output "instance_role_arn" {
  description = "Role attached to the instance."
  value       = aws_iam_role.instance.arn
}

output "ecr_repository_url" {
  description = "ECR repository the instance pulls from."
  value       = data.aws_ecr_repository.app.repository_url
}
