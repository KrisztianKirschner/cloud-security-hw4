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

resource "aws_vpc" "main" {
  cidr_block = "10.0.0.0/16"
  tags       = { Name = "hw4-${var.environment}-vpc" }
}

resource "aws_subnet" "example" {
  vpc_id            = aws_vpc.main.id
  cidr_block        = "10.0.1.0/24"
  availability_zone = "eu-central-1a"
  tags              = { Name = "hw4-${var.environment}-subnet" }
}