variable "region" {
  description = "AWS region for the state bucket and the ECR repository."
  type        = string
  default     = "ap-southeast-1"
}

variable "name" {
  description = "Short name prefix for resources (kept short: S3 bucket names are limited to 63 characters)."
  type        = string
  default     = "chc-devops"
}
