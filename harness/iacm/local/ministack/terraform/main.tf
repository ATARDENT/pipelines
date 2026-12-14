terraform {
  required_version = ">= 1.8, < 2.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "6.75.0"
    }
  }
}

variable "endpoint" {
  type        = string
  description = "MiniStack endpoint as seen from the Terraform container."
  default     = "http://host.docker.internal:4566"
}

variable "cluster_name" {
  type    = string
  default = "pipelines-ministack-sit"
}

provider "aws" {
  region                      = "us-east-1"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_metadata_api_check     = true
  skip_requesting_account_id  = true

  endpoints {
    eks = var.endpoint
  }
}

resource "aws_eks_cluster" "local" {
  name     = var.cluster_name
  role_arn = "arn:aws:iam::000000000000:role/eks"

  vpc_config {
    subnet_ids = ["subnet-00000001"]
  }
}

output "cluster_name" {
  value = aws_eks_cluster.local.id
}
