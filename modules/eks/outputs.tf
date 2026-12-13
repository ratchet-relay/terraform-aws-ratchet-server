output "node_role_arn" {
  description = "IAM role of the server pods, or null with identity = none."
  value       = try(aws_iam_role.this["node"].arn, null)
}

output "external_dns_role_arn" {
  description = "IAM role of external-dns, or null without external_dns. Under IRSA, annotate external-dns's ServiceAccount with it (eks.amazonaws.com/role-arn); under Pod Identity, the association is made here."
  value       = try(aws_iam_role.this["external_dns"].arn, null)
}

output "pod_names" {
  description = "Each node's pod, `<fullname>-<node>-0`, by node name: the names the secret policy matches under Pod Identity."
  value       = local.pod_names
}

output "service_account" {
  description = "{ namespace, name } of the chart's ServiceAccount, which the pods' role trusts."
  value       = { namespace = var.namespace, name = local.service_account }
}

output "storage_class" {
  description = "The data volumes' storage class: { name, provisioner, parameters }. gp3 on the EBS CSI driver, encrypted with data_volume.kms_key_arn (or the default EBS key), and tagged ratchet:cluster = <name> and ratchet:volume = data, so the backup module snapshots the volumes. chart_values has the chart make it."
  value       = local.storage_class
}

output "secret_provider_classes" {
  description = "With secrets_store_csi, the SecretProviderClass manifests the chart's volumes name, as YAML documents: one for each node's TLS files, one for its KEK, and one for the CA certificates. Apply them before the chart, for example with kubectl apply -f. Empty otherwise."
  value       = join("", [for k in sort(keys(local.secret_provider_classes)) : "---\n${yamlencode(local.secret_provider_classes[k])}"])
}

output "chart_values" {
  description = "Values for the ratchet-server chart: what this module knows (names, nodes, storage, volumes, identity, load balancers). Write them with yamlencode and give your own values after them with another -f. Install the chart into namespace."
  value       = local.chart_values
}
