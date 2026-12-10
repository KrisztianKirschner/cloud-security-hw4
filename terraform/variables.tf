variable "environment" {
  description = "Deployment environment: dev, test or prod (set in envs/<env>.tfvars)"
  type        = string

  validation {
    condition     = contains(["dev", "test", "prod"], var.environment)
    error_message = "environment must be dev, test or prod."
  }
}

variable "allow_ssh" {
  description = "Open port 22 to ssh_allowed_cidr (set per environment in envs/<env>.tfvars)"
  type        = bool
  default     = false

  # An unset GitHub secret arrives as "", so treat "" the same as not set.
  validation {
    condition     = !var.allow_ssh || (var.ssh_allowed_cidr != null && var.ssh_allowed_cidr != "")
    error_message = "allow_ssh = true needs ssh_allowed_cidr (set TF_VAR_ssh_allowed_cidr or the SSH_ALLOWED_CIDR secret)."
  }
}

variable "ssh_allowed_cidr" {
  description = "The single IPv4 address allowed to SSH, as x.x.x.x/32"
  type        = string
  default     = null
  sensitive   = true

  validation {
    condition     = var.ssh_allowed_cidr == null || var.ssh_allowed_cidr == "" || can(regex("^\\d{1,3}(\\.\\d{1,3}){3}/32$", var.ssh_allowed_cidr))
    error_message = "ssh_allowed_cidr must be one IPv4 address with /32, e.g. 203.0.113.25/32."
  }
}

variable "enable_asg" {
  description = "Run the VM in an auto scaling group instead of a single instance (prod)"
  type        = bool
  default     = false
}

variable "associate_public_ip" {
  description = "Give the auto scaling group's VMs a public IP (set to false to detach it)"
  type        = bool
  default     = true
}
