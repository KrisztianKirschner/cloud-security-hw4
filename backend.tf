terraform {
  backend "s3" {
    region       = "eu-central-1"
    use_lockfile = true
    encrypt      = true
  }
}
