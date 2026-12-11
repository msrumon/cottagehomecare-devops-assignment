locals {
  deploy_script = templatefile("${path.module}/deploy-app.sh.tftpl", {
    registry       = local.registry
    repository_url = data.aws_ecr_repository.app.repository_url
    region         = var.region
    log_group      = aws_cloudwatch_log_group.app.name
    app_port       = var.app_port
    log_level      = var.app_log_level
    environment    = var.environment
  })
}

resource "aws_instance" "app" {
  ami                    = data.aws_ami.al2023.id
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.public.id
  vpc_security_group_ids = [aws_security_group.app.id]
  iam_instance_profile   = aws_iam_instance_profile.instance.name

  user_data = templatefile("${path.module}/user_data.sh.tftpl", {
    deploy_script     = local.deploy_script
    initial_image_tag = var.initial_image_tag
  })
  user_data_replace_on_change = true

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = 8
    encrypted   = true
  }

  tags = {
    Name = "${local.prefix}-app"
  }

  lifecycle {
    ignore_changes = [ami]
  }
}
