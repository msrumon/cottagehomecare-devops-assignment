data "aws_ecr_repository" "app" {
  name = "${var.name}-app"
}

data "aws_iam_openid_connect_provider" "github" {
  url = "https://token.actions.githubusercontent.com"
}

data "aws_availability_zones" "available" {
  state = "available"
}

data "aws_ami" "al2023" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-kernel-*-x86_64"]
  }

  filter {
    name   = "architecture"
    values = ["x86_64"]
  }
}

locals {
  prefix   = "${var.name}-${var.environment}"
  registry = "${data.aws_ecr_repository.app.registry_id}.dkr.ecr.${var.region}.amazonaws.com"
}
