output "endpoints" {
  description = "Where clients connect: any node."
  value       = module.ratchet.endpoints
}

output "instance_ids" {
  description = "The nodes' instances, for Session Manager."
  value       = module.ratchet.instance_ids
}

output "found_cluster" {
  description = "Run these once, after every node is up, with the admin client's cert and key."
  value       = module.ratchet.found_cluster
}

output "client_secret_arns" {
  description = "Secrets of the admin and monitor clients' certs and keys."
  value       = module.ratchet.client_secret_arns
}
