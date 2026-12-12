# The pki module with a node CA made outside it, whose key is in a secret.

variable "node_ca_cert_file" {
  description = "PEM certificate of the brought node CA."
  type        = string
}

variable "node_ca_key_secret_arn" {
  description = "Secret that holds the PEM key of the brought node CA."
  type        = string
}

module "pki" {
  source = "../../../../modules/pki"

  name         = "byo"
  trust_domain = "example.org"
  nodes        = { ratchet-0 = "ratchet-0.mq.internal" }
  node_ca = {
    cert_pem       = file(var.node_ca_cert_file)
    key_secret_arn = var.node_ca_key_secret_arn
  }
  client_ca               = { generate = true }
  recovery_window_in_days = 0
}

output "certificate_expiry" {
  value = module.pki.certificate_expiry
}

output "node_certificate_expiry" {
  value = module.pki.node_certificate_expiry
}
