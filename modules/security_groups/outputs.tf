output "security_group_id" {
  description = "Security group of the nodes."
  value       = aws_security_group.node.id
}
