output "endpoint" {
  description = "Where clients connect."
  value       = module.ratchet.endpoints["ratchet-0"]
}

output "instance_id" {
  description = "The node's instance, for Session Manager."
  value       = module.ratchet.instance_ids["ratchet-0"]
}

output "node_ca_cert_pem" {
  description = "The CA that clients check the node against (--ca)."
  value       = module.ratchet.node_ca_cert_pem
}

output "client_secret_arns" {
  description = "Secrets of the admin and monitor clients' certs and keys."
  value       = module.ratchet.client_secret_arns
}
