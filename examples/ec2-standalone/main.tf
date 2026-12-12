# One standalone node with generated CAs: for a trial. A cluster you keep should bring its own CAs
# (see modules/pki).

provider "aws" {
  region = var.region
}

module "ratchet_server" {
  source = "../.."

  name         = "trial"
  vpc_id       = var.vpc_id
  zone_name    = "ratchet.internal"
  trust_domain = "trial.example.org"
  # Set here, not as a variable default: each release of this module moves it to the current server release.
  server_version = "0.1.0-rc.1"

  nodes = {
    ratchet-0 = { subnet_id = var.subnet_id, role = "standalone", instance_type = "t4g.medium" }
  }

  clients = {
    admin   = "spiffe://trial.example.org/admin"
    monitor = "spiffe://trial.example.org/monitor"
  }
  admin_client   = "admin"
  monitor_client = "monitor"

  node_ca            = { generate = true }
  client_ca          = { generate = true }
  client_cidr_blocks = var.client_cidr_blocks

  data_volume             = { size_gib = 20 }
  final_snapshot          = false
  recovery_window_in_days = 0
}
