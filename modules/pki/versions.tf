terraform {
  # Write-only arguments (1.11) keep every private key out of the state.
  required_version = ">= 1.11"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0"
    }
    # 3.9: ephemeral random_bytes.
    random = {
      source  = "hashicorp/random"
      version = ">= 3.9"
    }
    # 4.4: private_key_pem_wo and ca_private_key_pem_wo.
    tls = {
      source  = "hashicorp/tls"
      version = ">= 4.4"
    }
  }
}
