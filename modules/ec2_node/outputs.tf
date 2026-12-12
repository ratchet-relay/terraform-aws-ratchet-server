output "instance_id" {
  description = "ID of the instance. It changes when the instance is replaced."
  value       = aws_instance.this.id
}

output "private_ip" {
  description = "Private IP of the node, for its DNS record. It stays across instance replacements."
  value       = aws_network_interface.this.private_ip
}

output "network_interface_id" {
  description = "Network interface of the node."
  value       = aws_network_interface.this.id
}

output "data_volume_id" {
  description = "EBS volume of the node's data."
  value       = aws_ebs_volume.data.id
}

output "availability_zone" {
  description = "Availability zone of the node: its zone in rr.conf."
  value       = local.zone
}

output "role_name" {
  description = "IAM role of the node."
  value       = aws_iam_role.this.name
}

output "rr_conf" {
  description = "The rr.conf that the node runs with."
  value       = local.rr_conf
}

output "bootstrap" {
  description = "The bootstrap script in the instance's user data. It holds secret ARNs, never secrets."
  value       = local.bootstrap
}
