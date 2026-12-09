variable "environment" {
  description = "Deployment environment: dev, test or prod (set in envs/<env>.tfvars)"
  type        = string

  validation {
    condition     = contains(["dev", "test", "prod"], var.environment)
    error_message = "environment must be dev, test or prod."
  }
}
