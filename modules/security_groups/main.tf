# One security group for the nodes. Peers and clients use the same port: node links and client
# connections are both mutual TLS on the listener.

resource "aws_security_group" "node" {
  name        = "ratchet-${var.name}-node"
  description = "Ratchet Relay ${var.name} nodes"
  vpc_id      = var.vpc_id
  tags        = merge(var.tags, { Name = "ratchet-${var.name}-node" })
}

resource "aws_vpc_security_group_ingress_rule" "peers" {
  security_group_id            = aws_security_group.node.id
  description                  = "Ratchet Relay links between nodes"
  referenced_security_group_id = aws_security_group.node.id
  ip_protocol                  = "tcp"
  from_port                    = var.port
  to_port                      = var.port
  tags                         = var.tags
}

resource "aws_vpc_security_group_ingress_rule" "client_cidr" {
  for_each = toset(var.client_cidr_blocks)

  security_group_id = aws_security_group.node.id
  description       = "Ratchet Relay clients"
  cidr_ipv4         = each.value
  ip_protocol       = "tcp"
  from_port         = var.port
  to_port           = var.port
  tags              = var.tags
}

resource "aws_vpc_security_group_ingress_rule" "client_group" {
  for_each = toset(var.client_security_group_ids)

  security_group_id            = aws_security_group.node.id
  description                  = "Ratchet Relay clients"
  referenced_security_group_id = each.value
  ip_protocol                  = "tcp"
  from_port                    = var.port
  to_port                      = var.port
  tags                         = var.tags
}

# The nodes pull the server image from ghcr.io and call the AWS APIs, so by default they may
# connect anywhere: egress_cidr_blocks narrows it.
#trivy:ignore:AVD-AWS-0104
resource "aws_vpc_security_group_egress_rule" "out" {
  for_each = toset(var.egress_cidr_blocks)

  security_group_id = aws_security_group.node.id
  description       = "Ratchet Relay nodes: peers, ghcr.io and AWS APIs"
  cidr_ipv4         = each.value
  ip_protocol       = "-1"
  tags              = var.tags
}
