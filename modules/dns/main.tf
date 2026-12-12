# The names of the nodes. A node's name and port are its identity in the cluster, and its
# certificate names them, so the names come from here and never from an instance.

resource "aws_route53_zone" "this" {
  count = var.create_zone ? 1 : 0

  name    = var.zone_name
  comment = "Ratchet Relay node names"
  tags    = var.tags

  dynamic "vpc" {
    for_each = var.vpc_ids
    content {
      vpc_id = vpc.value
    }
  }
}

data "aws_route53_zone" "given" {
  count = var.create_zone ? 0 : 1

  zone_id = var.zone_id
}

locals {
  zone_id = var.create_zone ? aws_route53_zone.this[0].zone_id : var.zone_id
  fqdns   = { for n in var.node_names : n => "${n}.${var.zone_name}" }
}

resource "terraform_data" "zone_name_check" {
  count = var.create_zone ? 0 : 1

  lifecycle {
    precondition {
      condition     = trimsuffix(data.aws_route53_zone.given[0].name, ".") == var.zone_name
      error_message = "The zone ${var.zone_id} is not named ${var.zone_name}."
    }
  }
}

resource "aws_route53_record" "node" {
  for_each = var.records

  zone_id = local.zone_id
  name    = local.fqdns[each.key]
  type    = "A"
  ttl     = var.ttl
  records = each.value
}
