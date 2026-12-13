terraform {
  required_version = ">= 1.11"

  # The modules' own minimums. PROVIDER_PINS=minimum pins exactly these.
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = ">= 3.9"
    }
    tls = {
      source  = "hashicorp/tls"
      version = ">= 4.4"
    }
  }
}
