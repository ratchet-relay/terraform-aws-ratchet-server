output "zone_id" {
  description = "ID of the private hosted zone."
  value       = local.zone_id
}

output "zone_arn" {
  description = "ARN of the private hosted zone, for the IAM policy of external-dns."
  value       = var.create_zone ? aws_route53_zone.this[0].arn : data.aws_route53_zone.given[0].arn
}

output "zone_name" {
  description = "Name of the private hosted zone."
  value       = var.zone_name
}

output "fqdns" {
  description = "Name of each node, `<node name>.<zone_name>`, by node name. Known at plan time: pass it to the pki module's nodes."
  value       = local.fqdns
}
