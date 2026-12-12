# The pki module with both CAs made by the module.

variable "key_version" {
  description = "Passed to the module, to test rotation."
  type        = number
  default     = 1
}

module "pki" {
  source = "../../../../modules/pki"

  name         = "gen"
  trust_domain = "example.org"
  nodes = {
    ratchet-0 = "ratchet-0.mq.internal"
    ratchet-1 = "ratchet-1.mq.internal"
  }
  clients = {
    admin   = "spiffe://example.org/rr/admin"
    monitor = "spiffe://example.org/rr/monitor"
  }
  node_readable_clients   = ["monitor"]
  key_version             = var.key_version
  ca_key_readers          = ["arn:aws:iam::123456789012:role/ci-plan"]
  node_ca                 = { generate = true }
  client_ca               = { generate = true }
  recovery_window_in_days = 0
}

output "ca_key_readers" {
  value = module.pki.ca_key_readers
}

output "node_ids" {
  value = module.pki.node_ids
}

output "certificate_expiry" {
  value = module.pki.certificate_expiry
}

output "node_certificate_expiry" {
  value = module.pki.node_certificate_expiry
}
