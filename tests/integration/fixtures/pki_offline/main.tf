# The pki module with both CAs offline: their keys stay with the test, which signs the CSRs.

variable "ca_dir" {
  description = "Folder with nodes-ca.pem and clients-ca.pem."
  type        = string
}

variable "signed_dir" {
  description = "Folder of the signed certificates: <signed_dir>/<path>/<name>.crt."
  type        = string
}

variable "cert_early_renewal_hours" {
  description = "Passed to the module, to test renewal."
  type        = number
  default     = 720
}

variable "key_version" {
  description = "Passed to the module, to test rotation."
  type        = number
  default     = 1
}

module "pki" {
  source = "../../../../modules/pki"

  name         = "off"
  trust_domain = "example.org"
  nodes = {
    ratchet-0 = "ratchet-0.mq.internal"
    ratchet-1 = "ratchet-1.mq.internal"
  }
  clients     = { admin = "spiffe://example.org/rr/admin" }
  key_version = var.key_version

  cert_early_renewal_hours = var.cert_early_renewal_hours
  node_ca                  = { cert_pem = file("${var.ca_dir}/nodes-ca.pem"), offline = true }
  client_ca                = { cert_pem = file("${var.ca_dir}/clients-ca.pem"), offline = true }
  # As the README shows: <name>.crt only, not the server-ca.crt next to a client's.
  signed_certificates = {
    for f in fileset(var.signed_dir, "*/*/*.crt") : dirname(f) => file("${var.signed_dir}/${f}")
    if basename(f) == "${basename(dirname(f))}.crt"
  }
  recovery_window_in_days = 0
}

output "certificate_requests" {
  value = module.pki.certificate_requests
}

output "certificates_to_sign" {
  value = module.pki.certificates_to_sign
}

output "ca_key_readers" {
  value = module.pki.ca_key_readers
}

output "certificate_expiry" {
  value = module.pki.certificate_expiry
}

output "node_certificate_expiry" {
  value = module.pki.node_certificate_expiry
}
