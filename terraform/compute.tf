# Latest Amazon Linux 2023 image (x86_64), published by Amazon.
data "aws_ami" "al2023" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-x86_64"]
  }
}

resource "aws_key_pair" "admin" {
  count = var.allow_ssh ? 1 : 0

  key_name   = "hw4-${var.environment}-key"
  public_key = file("${path.module}/keys/hw4-dev.pub")
}

resource "terraform_data" "access_mode" {
  input = var.allow_ssh
}

resource "aws_instance" "vm" {
  ami                         = data.aws_ami.al2023.id
  instance_type               = "t3.micro"
  subnet_id                   = aws_subnet.example.id
  vpc_security_group_ids      = [aws_security_group.vm.id]
  associate_public_ip_address = true
  key_name                    = var.allow_ssh ? aws_key_pair.admin[0].key_name : null

  # Require IMDSv2 tokens for the instance metadata service (blocks SSRF-style credential theft).
  metadata_options {
    http_tokens = "required"
  }

  # Encrypted root disk
  root_block_device {
    encrypted   = true
    volume_type = "gp3"
  }

  # "standard" stops t3 burst credits from being billed when the CPU runs hot.
  credit_specification {
    cpu_credits = "standard"
  }

  lifecycle {
    ignore_changes       = [ami]
    replace_triggered_by = [terraform_data.access_mode]
  }

  tags = { Name = "hw4-${var.environment}-vm" }
}
