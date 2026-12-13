# Three clustered nodes on an existing EKS cluster, one per availability zone, with CAs you bring:
# names in a private zone that external-dns fills, certificates and KEKs in Secrets Manager that
# each pod reads through EKS Pod Identity, gp3 data volumes with daily snapshots, and the values
# for the ratchet-server Helm chart.

provider "aws" {
  region = var.region
}

locals {
  name  = "orders"
  nodes = ["ratchet-0", "ratchet-1", "ratchet-2"]
}

module "dns" {
  source = "../../modules/dns"

  zone_name  = "ratchet.internal"
  vpc_ids    = [var.vpc_id]
  node_names = local.nodes
  # No records here: external-dns points each name at its node's NLB.
}

module "pki" {
  source = "../../modules/pki"

  name         = local.name
  trust_domain = "example.org"
  nodes        = module.dns.fqdns

  clients = {
    admin   = "spiffe://example.org/ops/admin"
    monitor = "spiffe://example.org/ops/monitor"
  }
  node_readable_clients = ["monitor"]

  node_ca = {
    cert_pem       = file(var.node_ca_cert_file)
    key_secret_arn = var.node_ca_key_secret_arn
  }
  client_ca = {
    cert_pem       = file(var.client_ca_cert_file)
    key_secret_arn = var.client_ca_key_secret_arn
  }
}

# Finds the EKS data volumes by the tags the storage class puts on them, as it finds EC2's.
module "backup" {
  source = "../../modules/backup"

  name         = local.name
  kms_key_arns = compact([var.data_volume_kms_key_arn])
}

module "eks" {
  source = "../../modules/eks"

  name         = local.name
  cluster_name = var.cluster_name
  namespace    = "ratchet"

  nodes = {
    for i, n in local.nodes : n => { host = module.dns.fqdns[n], zone = var.zones[i] }
  }
  pki = module.pki

  admin_principal    = "spiffe://example.org/ops/admin"
  admin_secret_name  = "ratchet-admin"
  health_secret_name = "ratchet-monitor"
  # Set here, not as a variable default: each release of this module moves it to the current server release.
  server_version = "0.1.0-rc.1"

  data_volume              = { size_gib = 100, kms_key_arn = var.data_volume_kms_key_arn }
  ebs_csi_driver_role_name = var.ebs_csi_driver_role_name

  load_balancers = { source_ranges = var.client_cidr_blocks }
  external_dns   = { zone_arn = module.dns.zone_arn }
}
