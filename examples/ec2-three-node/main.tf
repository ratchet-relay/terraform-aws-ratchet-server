# Three clustered nodes in three availability zones, with CAs you bring.

provider "aws" {
  region = var.region
}

module "ratchet_server" {
  source = "../.."

  name         = "orders"
  vpc_id       = var.vpc_id
  zone_name    = "ratchet.internal"
  trust_domain = "example.org"
  # Set here, not as a variable default: each release of this module moves it to the current server release.
  server_version = "0.1.0-rc.1"

  nodes = {
    ratchet-0 = { subnet_id = var.subnet_ids[0] }
    ratchet-1 = { subnet_id = var.subnet_ids[1] }
    ratchet-2 = { subnet_id = var.subnet_ids[2] }
  }

  clients = {
    admin   = "spiffe://example.org/ops/admin"
    monitor = "spiffe://example.org/ops/monitor"
  }
  admin_client   = "admin"
  monitor_client = "monitor"

  node_ca = {
    cert_pem       = file(var.node_ca_cert_file)
    key_secret_arn = var.node_ca_key_secret_arn
  }
  client_ca = {
    cert_pem       = file(var.client_ca_cert_file)
    key_secret_arn = var.client_ca_key_secret_arn
  }

  client_cidr_blocks = var.client_cidr_blocks
}
