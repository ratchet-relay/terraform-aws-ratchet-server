# Plan-only tests with a mocked AWS provider: no AWS account needed.

mock_provider "aws" {}

variables {
  name                      = "orders"
  vpc_id                    = "vpc-0123456789abcdef0"
  client_cidr_blocks        = ["10.1.0.0/16", "10.2.0.0/16"]
  client_security_group_ids = ["sg-0aaaaaaaaaaaaaaaa"]
}

run "one_port_for_peers_and_clients" {
  command = plan

  assert {
    condition     = aws_security_group.node.name == "ratchet-orders-node"
    error_message = "The group is ratchet-<name>-node."
  }

  assert {
    condition = alltrue(concat(
      [aws_vpc_security_group_ingress_rule.peers.from_port == 7443, aws_vpc_security_group_ingress_rule.peers.to_port == 7443],
      [for r in aws_vpc_security_group_ingress_rule.client_cidr : r.from_port == 7443 && r.to_port == 7443 && r.ip_protocol == "tcp"],
      [for r in aws_vpc_security_group_ingress_rule.client_group : r.from_port == 7443 && r.to_port == 7443],
    ))
    error_message = "Every ingress rule opens only the listener port."
  }

  assert {
    condition     = toset(keys(aws_vpc_security_group_ingress_rule.client_cidr)) == toset(var.client_cidr_blocks)
    error_message = "One rule per client CIDR block."
  }

  assert {
    condition     = keys(aws_vpc_security_group_ingress_rule.client_group) == ["sg-0aaaaaaaaaaaaaaaa"]
    error_message = "One rule per client security group."
  }
}

run "port_is_configurable" {
  command = plan

  variables {
    port = 8443
  }

  assert {
    condition     = aws_vpc_security_group_ingress_rule.peers.from_port == 8443
    error_message = "The rules follow port."
  }
}

run "refuses_the_internet" {
  command = plan

  variables {
    client_cidr_blocks = ["0.0.0.0/0"]
  }

  expect_failures = [var.client_cidr_blocks]
}

run "refuses_ipv6_client_blocks" {
  command = plan

  variables {
    client_cidr_blocks = ["::/0"]
  }

  expect_failures = [var.client_cidr_blocks]
}
