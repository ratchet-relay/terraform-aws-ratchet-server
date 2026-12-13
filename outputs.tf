locals {
  clustered     = sort([for k, n in var.nodes : k if n.role == "clustered"])
  read_replicas = sort([for k, n in var.nodes : k if n.role == "read_replica"])
  endpoint      = { for k in keys(var.nodes) : k => "${module.dns.fqdns[k]}:${var.port}" }
}

output "endpoints" {
  description = "host:port of each node, by node name: what clients and peers dial."
  value       = local.endpoint
}

output "server_versions" {
  description = "Server version of each node, by node name, as its release tag."
  value       = local.server_versions
}

output "images" {
  description = "Server image of each node, by node name."
  value       = local.images
}

output "node_ids" {
  description = "SPIFFE ID of each node, by node name."
  value       = module.pki.node_ids
}

output "private_ips" {
  description = "Private IP of each node, by node name."
  value       = { for k, n in module.node : k => n.private_ip }
}

output "instance_ids" {
  description = "Instance of each node, by node name, for Session Manager."
  value       = { for k, n in module.node : k => n.instance_id }
}

output "data_volume_ids" {
  description = "EBS data volume of each node, by node name. It outlives the instance."
  value       = { for k, n in module.node : k => n.data_volume_id }
}

output "rr_conf" {
  description = "The rr.conf of each node, by node name."
  value       = { for k, n in module.node : k => n.rr_conf }
}

output "security_group_id" {
  description = "Security group of the nodes."
  value       = module.security_groups.security_group_id
}

output "zone_id" {
  description = "Private hosted zone of the node names."
  value       = module.dns.zone_id
}

output "node_ca_cert_pem" {
  description = "Certificate of the node CA: the --ca of clients."
  value       = module.pki.node_ca_cert_pem
}

output "client_ca_cert_pem" {
  description = "Certificate of the client CA."
  value       = module.pki.client_ca_cert_pem
}

output "client_secret_arns" {
  description = "Secrets of each client's cert and key, by client name."
  value       = module.pki.client_secret_arns
}

output "secret_name_prefix" {
  description = "Prefix of every secret of the cluster."
  value       = module.pki.secret_name_prefix
}

output "certificate_expiry" {
  description = "End date of each certificate (RFC 3339), by its path under secret_name_prefix: ca/nodes, ca/clients, node/<name> and client/<name>. See the README on renewal."
  value       = module.pki.certificate_expiry
}

output "node_certificate_expiry" {
  description = "Earliest end date (RFC 3339) of what each node needs, by node name: its own certificate, the node CA and the client CA. Alarm on it."
  value       = module.pki.node_certificate_expiry
}

output "certificate_requests" {
  description = "Under an offline CA, by path (node/<name>, client/<name>): { csr_pem, uri, ca, command }, to sign where the CA key lives. See the pki module."
  value       = module.pki.certificate_requests
}

output "certificates_to_sign" {
  description = "Paths under an offline CA to sign and give back in signed_certificates: new or rekeyed, or due for renewal. A node in it cannot start until its certificate is applied."
  value       = module.pki.certificates_to_sign
}

output "monitoring" {
  description = "With monitoring on: { log_group_name, alarm_topic_arn, kms_key_arn, metric_namespace, alarm_names }, alarm_names by node name. null with monitoring off."
  value = var.monitoring == null ? null : {
    log_group_name   = module.monitoring[0].log_group_name
    alarm_topic_arn  = module.monitoring[0].alarm_topic_arn
    kms_key_arn      = module.monitoring[0].kms_key_arn
    metric_namespace = module.monitoring[0].metric_namespace
    alarm_names      = module.monitoring[0].alarm_names
  }
}

output "backup" {
  description = "With backup on: { policy_id, role_arn, target_tags }. null with backup off."
  value = var.backup == null ? null : {
    policy_id   = module.backup[0].policy_id
    role_arn    = module.backup[0].role_arn
    target_tags = module.backup[0].target_tags
  }
}

output "found_cluster" {
  description = "The commands that found the cluster once every node is up, run as the admin client: start-cluster, then add-node for each read replica. Empty for a standalone node."
  value = length(local.clustered) == 0 ? [] : concat(
    [join(" ", concat(
      ["rr_cluster start-cluster"],
      [for k in local.clustered : "--node=${local.endpoint[k]}"],
      ["--cert=ADMIN_CERT --key=ADMIN_KEY --ca=nodes-ca.pem"],
    ))],
    [for k in local.read_replicas : "rr_cluster add-node --read-only --node=${local.endpoint[k]} --host=${module.dns.fqdns[local.clustered[0]]} --port=${var.port} --cert=ADMIN_CERT --key=ADMIN_KEY --ca=nodes-ca.pem"],
  )
}
