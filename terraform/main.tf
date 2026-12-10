provider "aws" {
  region = "eu-central-1"

  default_tags {
    tags = {
      Project     = "hw4"
      Environment = var.environment
      ManagedBy   = "terraform"
    }
  }
}
