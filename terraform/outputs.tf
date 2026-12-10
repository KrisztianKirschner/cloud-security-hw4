output "vpc_id" {
  description = "ID of the VPC"
  value       = aws_vpc.main.id
}

output "subnet_id" {
  description = "ID of the subnet"
  value       = aws_subnet.example.id
}

output "instance_id" {
  description = "ID of the VM"
  value       = aws_instance.vm.id
}

output "instance_public_ip" {
  description = "Public IP of the VM"
  value       = aws_instance.vm.public_ip
  sensitive   = true
}