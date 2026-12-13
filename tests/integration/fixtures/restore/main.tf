# A standalone node restored from a snapshot of its data volume: the restore replaces the volume
# and the instance, keeps the node's address, and leaves a final snapshot of the old volume.

variable "restore_snapshot_id" {
  description = "Snapshot to restore the node's data volume from."
  type        = string
  default     = null
}

resource "aws_vpc" "this" {
  cidr_block = "10.1.0.0/16"
}

resource "aws_subnet" "this" {
  vpc_id            = aws_vpc.this.id
  availability_zone = "us-east-1a"
  cidr_block        = "10.1.1.0/24"
}

# As in ec2_cluster: moto drops a zone's VPC association.
resource "aws_route53_zone" "this" {
  name = "solo.internal"

  vpc {
    vpc_id = aws_vpc.this.id
  }

  lifecycle {
    ignore_changes = [vpc]
  }
}

module "solo" {
  source = "../../../.."

  name           = "rs"
  vpc_id         = aws_vpc.this.id
  zone_name      = "solo.internal"
  create_zone    = false
  zone_id        = aws_route53_zone.this.zone_id
  trust_domain   = "example.org"
  server_version = "0.1.0"

  nodes = {
    solo = { subnet_id = aws_subnet.this.id, role = "standalone", restore_snapshot_id = var.restore_snapshot_id }
  }

  node_ca                 = { generate = true }
  client_ca               = { generate = true }
  recovery_window_in_days = 0
  final_snapshot          = true
}

output "node" {
  value = {
    instance_ids    = module.solo.instance_ids
    private_ips     = module.solo.private_ips
    data_volume_ids = module.solo.data_volume_ids
  }
}
