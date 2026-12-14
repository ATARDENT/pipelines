terraform {
  required_version = ">= 1.8, < 2.0"

  required_providers {
    vultr = {
      source  = "vultr/vultr"
      version = "2.33.2"
    }
  }

  backend "s3" {
    encrypt      = true
    use_lockfile = true
  }
}

provider "vultr" {}
