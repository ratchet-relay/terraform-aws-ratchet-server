output "secret_name_prefix" {
  description = "Prefix of every secret of the cluster: `ratchet/<name>`."
  value       = local.prefix
}

output "kms_key_arn" {
  description = "KMS key that encrypts the secrets. Readers need kms:Decrypt on it."
  value       = local.kms_key_arn
}

output "node_ids" {
  description = "SPIFFE ID of each node, `spiffe://<trust_domain>/node/<host>:<port>`, by node name."
  value       = local.node_ids
}

output "ca_key_readers" {
  description = "Principals that may read the key of a CA made here; empty when both CAs were brought."
  value       = local.ca_key_readers
}

output "node_ca_cert_pem" {
  description = "Certificate of the node CA (peer_tls_ca, and the --ca of clients)."
  value       = local.ca_cert_pem["nodes"]
}

output "client_ca_cert_pem" {
  description = "Certificate of the client CA (tls_ca)."
  value       = local.ca_cert_pem["clients"]
}

output "ca_cert_secret_arns" {
  description = "Secrets that hold the CA certificates: { nodes, clients }."
  value       = { for k in keys(local.cas) : k => aws_secretsmanager_secret.ca_cert[k].arn }
}

output "node_secret_arns" {
  description = "Secrets of each node, by node name: { cert, key, kek }. cert and key are PEM; kek is 32 bytes in base64."
  value = {
    for k in keys(var.nodes) : k => {
      cert = aws_secretsmanager_secret.leaf_cert["node/${k}"].arn
      key  = aws_secretsmanager_secret.leaf_key["node/${k}"].arn
      kek  = aws_secretsmanager_secret.kek[k].arn
    }
  }
}

output "client_secret_arns" {
  description = "Secrets of each client, by client name: { cert, key }, both PEM."
  value = {
    for k in keys(var.clients) : k => {
      cert = aws_secretsmanager_secret.leaf_cert["client/${k}"].arn
      key  = aws_secretsmanager_secret.leaf_key["client/${k}"].arn
    }
  }
}

output "node_policy_json" {
  description = "IAM policy for each node, by node name: read its own secrets, the CA certificates and the probe clients. Attach it to the instance role or the IRSA role."
  value       = { for k, d in data.aws_iam_policy_document.node : k => d.json }
}

output "certificate_expiry" {
  description = "End date of each stored certificate (RFC 3339), by its path under secret_name_prefix: ca/nodes, ca/clients, node/<name> and client/<name>. The first apply within cert_early_renewal_hours of a node or client certificate's end date renews it, except under an offline CA (see certificates_to_sign). A CA is never renewed here."
  value       = local.certificate_expiry
}

output "node_certificate_expiry" {
  description = "Earliest end date (RFC 3339) of what each node needs, by node name: its own certificate, the node CA and the client CA. Alarm on it. null while the node's certificate waits to be signed under an offline CA."
  value       = local.node_certificate_expiry
}

output "certificate_requests" {
  description = "Under an offline CA, by path (node/<name>, client/<name>): { csr_pem, uri, ca, command }. Sign csr_pem with the CA named by ca (nodes or clients) for the URI SAN uri; command is the rr_certgen line that does it, reading requests/<path>.csr and writing signed/<path>/<name>.crt. Empty for the other modes."
  value = {
    for k, l in local.offline_leaves : k => {
      csr_pem = tls_cert_request.leaf[k].cert_request_pem
      uri     = l.uri
      ca      = l.ca
      command = local.signing_commands[k]
    }
  }
}

output "certificates_to_sign" {
  description = "Paths under an offline CA to sign and give back in signed_certificates: those with no stored certificate for the key of their current CSR (a new node or client, new keys, or a certificate given for another key), and those within cert_early_renewal_hours of their end, in path order. Empty when nothing is due."
  value       = local.certificates_to_sign
}
