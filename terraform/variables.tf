variable "environment" {
  description = "Environment name. Selects names, the VPC range and the GitHub subject allowed to deploy."
  type        = string

  validation {
    condition     = contains(["staging", "production"], var.environment)
    error_message = "environment must be \"staging\" or \"production\"."
  }
}

variable "region" {
  description = "AWS region."
  type        = string
  default     = "ap-southeast-1"
}

variable "name" {
  description = "Name prefix shared with the bootstrap stack (it owns the ECR repository <name>-app)."
  type        = string
  default     = "chc-devops"
}

variable "instance_type" {
  description = "EC2 instance type (x86_64: the AMI lookup is for x86_64)."
  type        = string
  default     = "t3.micro"
}

variable "vpc_cidr" {
  description = "CIDR of the environment's VPC. Use a different range per environment."
  type        = string
}

variable "app_port" {
  description = "Host port the application is published on, and the only port opened in the security group."
  type        = number
  default     = 8080
}

variable "allowed_ingress_cidrs" {
  description = "Source ranges allowed to reach the application port."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "app_log_level" {
  description = "LOG_LEVEL passed to the container."
  type        = string
  default     = "info"
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention. Must be a value CloudWatch accepts (7, 14, 30, 60, 90, ...)."
  type        = number
  default     = 14
}

variable "github_subject" {
  description = "OIDC subject claim allowed to assume the deploy role, e.g. repo:OWNER/REPO:ref:refs/heads/main or repo:OWNER/REPO:environment:production."
  type        = string
}

variable "allow_image_push" {
  description = "Whether the deploy role may push images to ECR. Only the environment that builds images needs it."
  type        = bool
  default     = false
}

variable "initial_image_tag" {
  description = "Image tag the instance runs at first boot. Leave empty to install Docker only and let CI deploy."
  type        = string
  default     = ""
}
