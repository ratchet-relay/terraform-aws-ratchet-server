# Plan-only tests of the root module: how the modules are wired, and which node sets are refused.
# The real AWS provider with fake credentials, as in modules/pki (whose ephemeral resources a mock
# provider cannot run), with every data source overridden: nothing calls AWS. An override of a
# for_each module names its instance, so the runs with other nodes override their own.

provider "aws" {
  region                      = "us-east-1"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
}

override_data {
  target = module.pki.data.aws_caller_identity.current
  values = {
    account_id = "123456789012"
    arn        = "arn:aws:sts::123456789012:assumed-role/terraform/ci"
  }
}

override_data {
  target = module.pki.data.aws_iam_session_context.current
  values = {
    issuer_arn = "arn:aws:iam::123456789012:role/terraform"
  }
}

override_data {
  target = module.node["solo"].data.aws_subnet.this
  values = { availability_zone = "us-east-1a" }
}

override_data {
  target = module.node["solo"].data.aws_ec2_instance_type.this
  values = { supported_architectures = ["arm64"] }
}

override_data {
  target = module.node["solo"].data.aws_ssm_parameter.ami
  values = { insecure_value = "ami-0123456789abcdef0" }
}

variables {
  name         = "orders"
  vpc_id       = "vpc-0123456789abcdef0"
  zone_name    = "mq.internal"
  trust_domain = "example.org"
  image        = "ghcr.io/ratchet-relay/ratchet-server:v0.1.0"
  clients = {
    admin   = "spiffe://example.org/rr/admin"
    monitor = "spiffe://example.org/rr/monitor"
  }
  admin_client   = "admin"
  monitor_client = "monitor"
  node_ca        = { generate = true }
  client_ca      = { generate = true }
  nodes = {
    solo = { subnet_id = "subnet-0123456789abcdef0", role = "standalone" }
  }
}

run "standalone_node" {
  command = plan

  assert {
    condition     = output.endpoints == { solo = "solo.mq.internal:7443" }
    error_message = "The endpoint is <node name>.<zone_name>:<port>."
  }

  assert {
    condition     = output.node_ids == { solo = "spiffe://example.org/node/solo.mq.internal:7443" }
    error_message = "The node's certificate is for its name in the zone."
  }

  assert {
    condition     = length(output.found_cluster) == 0
    error_message = "A standalone node has nothing to found."
  }

  assert {
    condition = alltrue([for l in ["server_role = standalone", "admin_principal = spiffe://example.org/rr/admin"] :
    contains(split("\n", output.rr_conf["solo"]), l)])
    error_message = "rr.conf must carry the role and the admin client's ID."
  }

  assert {
    condition     = module.pki.ca_cert_secret_arns != null && length(module.pki.node_policy_json) == 1
    error_message = "pki must issue for the one node."
  }
}

run "three_clustered_and_a_replica" {
  command = plan

  override_data {
    target = module.node["ratchet-0"].data.aws_subnet.this
    values = { availability_zone = "us-east-1a" }
  }

  override_data {
    target = module.node["ratchet-0"].data.aws_ec2_instance_type.this
    values = { supported_architectures = ["arm64"] }
  }

  override_data {
    target = module.node["ratchet-0"].data.aws_ssm_parameter.ami
    values = { insecure_value = "ami-0123456789abcdef0" }
  }

  override_data {
    target = module.node["ratchet-1"].data.aws_subnet.this
    values = { availability_zone = "us-east-1a" }
  }

  override_data {
    target = module.node["ratchet-1"].data.aws_ec2_instance_type.this
    values = { supported_architectures = ["arm64"] }
  }

  override_data {
    target = module.node["ratchet-1"].data.aws_ssm_parameter.ami
    values = { insecure_value = "ami-0123456789abcdef0" }
  }

  override_data {
    target = module.node["ratchet-2"].data.aws_subnet.this
    values = { availability_zone = "us-east-1a" }
  }

  override_data {
    target = module.node["ratchet-2"].data.aws_ec2_instance_type.this
    values = { supported_architectures = ["arm64"] }
  }

  override_data {
    target = module.node["ratchet-2"].data.aws_ssm_parameter.ami
    values = { insecure_value = "ami-0123456789abcdef0" }
  }

  override_data {
    target = module.node["replica-0"].data.aws_subnet.this
    values = { availability_zone = "us-east-1a" }
  }

  override_data {
    target = module.node["replica-0"].data.aws_ec2_instance_type.this
    values = { supported_architectures = ["arm64"] }
  }

  override_data {
    target = module.node["replica-0"].data.aws_ssm_parameter.ami
    values = { insecure_value = "ami-0123456789abcdef0" }
  }

  variables {
    nodes = {
      ratchet-0 = { subnet_id = "subnet-0aaaaaaaaaaaaaaaa" }
      ratchet-1 = { subnet_id = "subnet-0bbbbbbbbbbbbbbbb" }
      ratchet-2 = { subnet_id = "subnet-0cccccccccccccccc", instance_type = "m7g.xlarge" }
      replica-0 = { subnet_id = "subnet-0aaaaaaaaaaaaaaaa", role = "read_replica" }
    }
  }

  assert {
    condition = output.found_cluster[0] == join(" ", [
      "rr_cluster start-cluster", "--node=ratchet-0.mq.internal:7443",
      "--node=ratchet-1.mq.internal:7443", "--node=ratchet-2.mq.internal:7443",
      "--cert=ADMIN_CERT --key=ADMIN_KEY --ca=nodes-ca.pem",
    ])
    error_message = "start-cluster must name the clustered nodes and no replica: ${output.found_cluster[0]}"
  }

  assert {
    condition     = length(output.found_cluster) == 2 && startswith(output.found_cluster[1], "rr_cluster add-node --read-only --node=replica-0.mq.internal:7443 ")
    error_message = "Each read replica must be added with add-node --read-only."
  }

  assert {
    condition     = length(module.node) == 4 && strcontains(output.rr_conf["replica-0"], "server_role = read_replica")
    error_message = "One ec2_node per node, each with its own role."
  }
}

run "refuses_two_clustered_nodes" {
  command = plan

  variables {
    nodes = {
      ratchet-0 = { subnet_id = "subnet-0aaaaaaaaaaaaaaaa" }
      ratchet-1 = { subnet_id = "subnet-0bbbbbbbbbbbbbbbb" }
    }
  }

  expect_failures = [var.nodes]
}

run "refuses_a_standalone_node_among_others" {
  command = plan

  variables {
    nodes = {
      ratchet-0 = { subnet_id = "subnet-0aaaaaaaaaaaaaaaa" }
      ratchet-1 = { subnet_id = "subnet-0bbbbbbbbbbbbbbbb" }
      ratchet-2 = { subnet_id = "subnet-0cccccccccccccccc" }
      solo      = { subnet_id = "subnet-0cccccccccccccccc", role = "standalone" }
    }
  }

  expect_failures = [var.nodes]
}

run "refuses_a_lone_clustered_node" {
  command = plan

  variables {
    nodes = { ratchet-0 = { subnet_id = "subnet-0aaaaaaaaaaaaaaaa" } }
  }

  expect_failures = [var.nodes]
}

run "refuses_an_unknown_role" {
  command = plan

  variables {
    nodes = { solo = { subnet_id = "subnet-0aaaaaaaaaaaaaaaa", role = "leader" } }
  }

  expect_failures = [var.nodes]
}

run "refuses_an_admin_client_not_in_clients" {
  command = plan

  variables {
    admin_client = "root"
  }

  expect_failures = [var.admin_client]
}
