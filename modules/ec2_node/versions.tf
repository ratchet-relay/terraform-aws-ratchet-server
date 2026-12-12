terraform {
  required_version = ">= 1.11"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.10" # 6.10: aws_instance primary_network_interface
    }
  }
}
