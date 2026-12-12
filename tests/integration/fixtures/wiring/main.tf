# dns names feed pki, pki feeds the instances, the instances feed the dns records: no cycle.
# Also an existing zone, and a KMS key and a zone made in the same apply.

variable "existing_zone_name" {
  description = "Name given for the existing zone; another name must fail the zone-name check."
  type        = string
  default     = "mq.internal"
}

locals {
  names = ["ratchet-0", "ratchet-1", "ratchet-2"]
}

resource "aws_vpc" "this" {
  cidr_block = "10.0.0.0/16"
}

module "dns" {
  source = "../../../../modules/dns"

  zone_name  = "mq.internal"
  vpc_ids    = [aws_vpc.this.id]
  node_names = local.names
  records    = { for k, i in terraform_data.instance : k => [i.output] }
}

module "pki" {
  source = "../../../../modules/pki"

  name                    = "wire"
  trust_domain            = "example.org"
  nodes                   = module.dns.fqdns
  node_ca                 = { generate = true }
  client_ca               = { generate = true }
  recovery_window_in_days = 0
}

# Stands in for an instance: it needs its node's policy, and its address feeds the record.
resource "terraform_data" "instance" {
  for_each = toset(local.names)

  input            = "10.0.1.${index(local.names, each.key) + 10}"
  triggers_replace = module.pki.node_policy_json[each.key]
}

module "dns_existing" {
  source = "../../../../modules/dns"

  create_zone = false
  zone_id     = module.dns.zone_id
  zone_name   = var.existing_zone_name
  node_names  = ["extra-0"]
  records     = { extra-0 = ["10.0.1.99"] }
}

resource "aws_kms_key" "own" {
  description = "Brought KMS key"
}

module "pki_own_kms" {
  source = "../../../../modules/pki"

  name                    = "ownkms"
  trust_domain            = "example.org"
  nodes                   = { n-0 = "n-0.mq.internal" }
  create_kms_key          = false
  kms_key_arn             = aws_kms_key.own.arn
  node_ca                 = { generate = true }
  client_ca               = { generate = true }
  recovery_window_in_days = 0
}

output "fqdns" {
  value = module.dns.fqdns
}

output "node_ids" {
  value = module.pki.node_ids
}

output "own_kms_used" {
  value = module.pki_own_kms.kms_key_arn == aws_kms_key.own.arn
}
