# Prod only (enable_asg = true): the VMs run in an auto scaling group instead of
# as a single instance. dev and test keep the single VM from compute.tf.

# Tags from the provider's default_tags, so the instances the ASG launches get them too.
data "aws_default_tags" "current" {}

# Blueprint for every VM the auto scaling group launches.
resource "aws_launch_template" "web" {
  count = var.enable_asg ? 1 : 0

  name_prefix   = "hw4-${var.environment}-web-"
  image_id      = data.aws_ami.al2023.id
  instance_type = "t3.micro"

  # Boot script: installs nginx and writes the web page (runs once, at first boot).
  user_data = base64encode(file("${path.module}/web.sh"))

  network_interfaces {
    associate_public_ip_address = var.associate_public_ip
    security_groups             = [aws_security_group.vm.id]
    delete_on_termination       = true
  }

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required" # IMDSv2 only
  }

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      encrypted   = true
      volume_type = "gp3"
    }
  }

  # "unlimited": in standard mode a new t3 starts with no CPU credits and is held at
  # its 10 % baseline, so the scaling policy could never reach its target.
  credit_specification {
    cpu_credits = "unlimited"
  }

  # Detailed monitoring: CPU metrics every minute instead of every 5 minutes,
  # so the scaling alarms react faster.
  monitoring {
    enabled = true
  }

  update_default_version = true
}

resource "aws_autoscaling_group" "web" {
  count = var.enable_asg ? 1 : 0

  name                = "hw4-${var.environment}-web"
  min_size            = 1
  max_size            = 2
  desired_capacity    = 1
  vpc_zone_identifier = [aws_subnet.example.id]

  health_check_type         = "EC2"
  health_check_grace_period = 120

  lifecycle {
    ignore_changes = [desired_capacity]
  }

  launch_template {
    id      = aws_launch_template.web[0].id
    version = aws_launch_template.web[0].latest_version
  }

  # When the launch template changes, replace the VMs instead of modifying them
  # (immutable infrastructure). Launch the new VM first, then remove the old one.
  instance_refresh {
    strategy = "Rolling"
    preferences {
      min_healthy_percentage = 100
      max_healthy_percentage = 200
    }
  }

  dynamic "tag" {
    for_each = merge(data.aws_default_tags.current.tags, { Name = "hw4-${var.environment}-web" })
    content {
      key                 = tag.key
      value               = tag.value
      propagate_at_launch = true
    }
  }
}

# Dynamic provisioning: keep the average CPU of the group around 25 %.
# Above it the ASG launches another VM (up to max_size), below it removes one.
resource "aws_autoscaling_policy" "cpu" {
  count = var.enable_asg ? 1 : 0

  name                   = "hw4-${var.environment}-cpu-target"
  autoscaling_group_name = aws_autoscaling_group.web[0].name
  policy_type            = "TargetTrackingScaling"

  target_tracking_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ASGAverageCPUUtilization"
    }
    target_value = 25
  }
}
