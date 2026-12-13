output "chart_values" {
  description = "Values for the ratchet-server chart: `terraform output -raw chart_values > eks-values.yaml`."
  value       = yamlencode(module.eks.chart_values)
}

output "secret_provider_classes" {
  description = "Apply before the chart: `terraform output -raw secret_provider_classes | kubectl apply -f -`."
  value       = module.eks.secret_provider_classes
}

output "client_secret_arns" {
  description = "Secrets of the admin and monitor clients' certs and keys, for the ratchet-admin and ratchet-monitor Secrets."
  value       = module.pki.client_secret_arns
}

output "pod_names" {
  description = "Each node's pod."
  value       = module.eks.pod_names
}

output "node_certificate_expiry" {
  description = "When each node's certificates run out. Apply within 30 days of it, then restart the node's pod."
  value       = module.pki.node_certificate_expiry
}
