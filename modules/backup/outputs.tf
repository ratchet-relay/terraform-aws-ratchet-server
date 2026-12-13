output "policy_id" {
  description = "ID of the Data Lifecycle Manager policy."
  value       = aws_dlm_lifecycle_policy.data.id
}

output "policy_arn" {
  description = "ARN of the Data Lifecycle Manager policy."
  value       = aws_dlm_lifecycle_policy.data.arn
}

output "role_arn" {
  description = "IAM role that DLM takes to make and delete the snapshots."
  value       = aws_iam_role.dlm.arn
}

output "target_tags" {
  description = "The tags that select the data volumes; each snapshot copies them and adds `ratchet:snapshot = scheduled`."
  value       = local.target_tags
}

output "kms_key_arns" {
  description = "Customer managed keys that the role may use for the snapshots and their copies."
  value       = var.kms_key_arns
}
