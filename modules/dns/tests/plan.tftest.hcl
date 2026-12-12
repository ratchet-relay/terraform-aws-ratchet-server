# Plan-only tests with a mocked AWS provider: no AWS account needed.

mock_provider "aws" {
  mock_data "aws_route53_zone" {
    defaults = {
      name = "mq.internal"
      arn  = "arn:aws:route53:::hostedzone/Z0EXISTING"
    }
  }
}

variables {
  zone_name  = "mq.internal"
  vpc_ids    = ["vpc-0123456789abcdef0"]
  node_names = ["ratchet-0", "ratchet-1", "ratchet-2"]
}

run "names_are_node_dot_zone" {
  command = plan

  assert {
    condition = output.fqdns == {
      ratchet-0 = "ratchet-0.mq.internal"
      ratchet-1 = "ratchet-1.mq.internal"
      ratchet-2 = "ratchet-2.mq.internal"
    }
    error_message = "fqdns must be <node name>.<zone_name>."
  }

  assert {
    condition     = length(aws_route53_zone.this) == 1 && length(aws_route53_record.node) == 0
    error_message = "With no records, only the zone is made."
  }
}

run "records_get_the_node_names" {
  command = plan

  variables {
    records = { ratchet-0 = ["10.0.1.10"], ratchet-2 = ["10.0.3.10"] }
    ttl     = 15
  }

  assert {
    condition     = aws_route53_record.node["ratchet-0"].name == "ratchet-0.mq.internal"
    error_message = "A record must be named <node>.<zone>."
  }

  assert {
    condition     = aws_route53_record.node["ratchet-0"].type == "A"
    error_message = "A record must be of type A."
  }

  assert {
    condition     = aws_route53_record.node["ratchet-0"].ttl == 15
    error_message = "A record must take the ttl input."
  }

  assert {
    condition     = aws_route53_record.node["ratchet-2"].records == toset(["10.0.3.10"])
    error_message = "ratchet-2 must point at 10.0.3.10."
  }

  assert {
    condition     = length(aws_route53_record.node) == 2
    error_message = "Only the nodes in records get a record."
  }
}

run "uses_an_existing_zone" {
  command = plan

  variables {
    create_zone = false
    zone_id     = "Z0EXISTING"
    vpc_ids     = []
  }

  assert {
    condition     = length(aws_route53_zone.this) == 0 && output.zone_id == "Z0EXISTING" && output.zone_arn == "arn:aws:route53:::hostedzone/Z0EXISTING"
    error_message = "With create_zone = false, the given zone is used and none is made."
  }
}

run "refuses_an_existing_zone_of_another_name" {
  command = plan

  variables {
    create_zone = false
    zone_id     = "Z0EXISTING"
    zone_name   = "other.internal"
    vpc_ids     = []
  }

  expect_failures = [terraform_data.zone_name_check]
}

run "refuses_a_zone_without_a_vpc" {
  command = plan

  variables {
    vpc_ids = []
  }

  expect_failures = [var.vpc_ids]
}

run "refuses_zone_id_while_creating" {
  command = plan

  variables {
    zone_id = "Z0EXISTING"
  }

  expect_failures = [var.zone_id]
}

run "refuses_a_record_for_an_unknown_node" {
  command = plan

  variables {
    records = { ratchet-9 = ["10.0.1.99"] }
  }

  expect_failures = [var.records]
}

run "refuses_a_bad_node_name" {
  command = plan

  variables {
    node_names = ["Ratchet_0"]
  }

  expect_failures = [var.node_names]
}

run "refuses_a_trailing_dot" {
  command = plan

  variables {
    zone_name = "mq.internal."
  }

  expect_failures = [var.zone_name]
}
