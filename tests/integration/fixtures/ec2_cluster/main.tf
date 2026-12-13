# The root module: three clustered nodes in three zones and a read replica, an existing zone,
# and monitoring with the replica held back.

variable "server_version" {
  description = "Server version. A change must replace every instance and keep its address and data."
  type        = string
  default     = "0.1.0"
}

variable "ratchet_0_version" {
  description = "Server version of ratchet-0 alone, as in the first step of a rolling upgrade."
  type        = string
  default     = null
}

variable "replica_monitoring" {
  description = "Monitoring of replica-0: false holds it back, as before turning it on one node at a time."
  type        = bool
  default     = false
}

resource "aws_vpc" "this" {
  cidr_block = "10.0.0.0/16"
}

resource "aws_subnet" "this" {
  for_each = { a = 1, b = 2, c = 3 }

  vpc_id            = aws_vpc.this.id
  availability_zone = "us-east-1${each.key}"
  cidr_block        = "10.0.${each.value}.0/24"
}

# The zone comes from here: moto drops a zone's VPC association, so a zone that the module
# made would be updated on every apply. The wiring fixture covers a zone made by the module.
resource "aws_route53_zone" "this" {
  name = "mq.internal"

  vpc {
    vpc_id = aws_vpc.this.id
  }

  lifecycle {
    ignore_changes = [vpc]
  }
}

module "cluster" {
  source = "../../../.."

  name           = "it"
  vpc_id         = aws_vpc.this.id
  zone_name      = "mq.internal"
  create_zone    = false
  zone_id        = aws_route53_zone.this.zone_id
  trust_domain   = "example.org"
  server_version = var.server_version

  nodes = {
    ratchet-0 = { subnet_id = aws_subnet.this["a"].id, server_version = var.ratchet_0_version }
    ratchet-1 = { subnet_id = aws_subnet.this["b"].id, private_ip = "10.0.2.50" }
    ratchet-2 = { subnet_id = aws_subnet.this["c"].id, instance_type = "m7i.large" }
    replica-0 = { subnet_id = aws_subnet.this["a"].id, role = "read_replica", monitoring = var.replica_monitoring }
  }

  clients = {
    admin   = "spiffe://example.org/admin"
    monitor = "spiffe://example.org/monitor"
  }
  admin_client   = "admin"
  monitor_client = "monitor"

  node_ca                 = { generate = true }
  client_ca               = { generate = true }
  client_cidr_blocks      = ["10.0.0.0/16"]
  settings                = { storage = { txlog_file_bytes = "512MB" } }
  recovery_window_in_days = 0
  final_snapshot          = false
  monitoring              = { log_retention_days = 7 }
}

output "cluster" {
  value = {
    endpoints       = module.cluster.endpoints
    private_ips     = module.cluster.private_ips
    instance_ids    = module.cluster.instance_ids
    images          = module.cluster.images
    data_volume_ids = module.cluster.data_volume_ids
    found_cluster   = module.cluster.found_cluster
    rr_conf         = module.cluster.rr_conf

    certificate_expiry      = module.cluster.certificate_expiry
    node_certificate_expiry = module.cluster.node_certificate_expiry
    monitoring              = module.cluster.monitoring
  }
}
