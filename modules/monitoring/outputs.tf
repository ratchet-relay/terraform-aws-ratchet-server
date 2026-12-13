output "log_group_name" {
  description = "Log group of the server log: `/ratchet/<name>`, one stream per reporting node."
  value       = aws_cloudwatch_log_group.this.name
}

output "log_group_arn" {
  description = "ARN of the log group."
  value       = aws_cloudwatch_log_group.this.arn
}

output "log_streams" {
  description = "Log stream of each reporting node, by node name: the node's name."
  value       = { for k, s in aws_cloudwatch_log_stream.node : k => s.name }
}

output "metric_namespace" {
  description = "CloudWatch namespace of the nodes' certificate metric, CertificateDaysLeft, with the dimensions Cluster and Node."
  value       = local.metric_namespace
}

output "node_policy_json" {
  description = "IAM policy of each reporting node, by node name: write its own log stream, and publish metrics in metric_namespace. Attach it to the node's role."
  value       = { for k, d in data.aws_iam_policy_document.node : k => d.json }
}

output "alarm_topic_arn" {
  description = "SNS topic that every alarm notifies: the one given, or the one made here. Subscribe to it."
  value       = local.alarm_topic_arn
}

output "kms_key_arn" {
  description = "KMS key of the log group and of the topic made here: the one given, or the one made here."
  value       = local.kms_key_arn
}

output "alarm_names" {
  description = "Alarms of each node, by node name: { system-status, instance-status, attached-ebs }, and certificate for a reporting node."
  value = {
    for k in keys(var.nodes) : k => merge(
      { for c in keys(local.status_checks) : c => aws_cloudwatch_metric_alarm.status["${k}/${c}"].alarm_name },
      contains(var.reporting_nodes, k) ? { certificate = aws_cloudwatch_metric_alarm.certificate[k].alarm_name } : {},
    )
  }
}
