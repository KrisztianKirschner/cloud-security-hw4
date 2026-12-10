# Firewall for the VM. Inbound traffic is denied unless a rule below allows it.
resource "aws_security_group" "vm" {
  name        = "hw4-${var.environment}-vm"
  description = "HW4 VM: inbound only what is explicitly allowed"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "hw4-${var.environment}-vm-sg" }
}

# SSH only from one IP, and only in environments where allow_ssh = true.
resource "aws_vpc_security_group_ingress_rule" "ssh" {
  count = var.allow_ssh ? 1 : 0

  security_group_id = aws_security_group.vm.id
  description       = "SSH from the administrator IP"
  ip_protocol       = "tcp"
  from_port         = 22
  to_port           = 22
  cidr_ipv4         = var.ssh_allowed_cidr
  tags              = { Name = "hw4-${var.environment}-ssh" }
}

resource "aws_vpc_security_group_ingress_rule" "http" {
  count = var.enable_asg ? 1 : 0

  security_group_id = aws_security_group.vm.id
  description       = "HTTP from anywhere"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = "0.0.0.0/0"
  tags              = { Name = "hw4-${var.environment}-http" }
}

# the VM needs outbound access for updates and packages.
resource "aws_vpc_security_group_egress_rule" "all" {
  security_group_id = aws_security_group.vm.id
  description       = "All outbound traffic"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
  tags              = { Name = "hw4-${var.environment}-egress" }
}
