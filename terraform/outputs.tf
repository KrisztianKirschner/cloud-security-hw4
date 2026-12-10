output "vpc_id" {
  description = "ID of the VPC"
  value       = aws_vpc.main.id
}

output "subnet_id" {
  description = "ID of the subnet"
  value       = aws_subnet.example.id
}

# one() returns null where there is no single VM (prod uses the auto scaling group).
output "instance_id" {
  description = "ID of the single VM (dev and test)"
  value       = one(aws_instance.vm[*].id)
}

output "instance_public_ip" {
  description = "Public IP of the single VM (dev and test)"
  value       = one(aws_instance.vm[*].public_ip)
  sensitive   = true
}