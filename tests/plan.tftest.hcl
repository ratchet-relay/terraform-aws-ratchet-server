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
  name           = "orders"
  vpc_id         = "vpc-0123456789abcdef0"
  zone_name      = "mq.internal"
  trust_domain   = "example.org"
  server_version = "0.1.0"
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
    condition     = output.images == { solo = "ghcr.io/ratchet-relay/ratchet-server:v0.1.0" }
    error_message = "The image is <image_repository>:v<server_version>."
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

  assert {
    condition     = toset(keys(output.node_certificate_expiry)) == toset(["solo"]) && length(output.certificate_expiry) == 5
    error_message = "The expiry outputs must cover the node, both CAs and both clients."
  }
}

run "monitoring_is_off_by_default" {
  command = plan

  assert {
    condition     = length(module.monitoring) == 0 && output.monitoring == null
    error_message = "Monitoring must be off unless asked for."
  }
}

run "monitoring_on" {
  command = plan

  variables {
    monitoring = { log_retention_days = 30 }
  }

  override_data {
    target = module.monitoring[0].data.aws_caller_identity.current
    values = { account_id = "123456789012" }
  }

  assert {
    condition     = output.monitoring.log_group_name == "/ratchet/orders" && output.monitoring.metric_namespace == "Ratchet"
    error_message = "The log group is /ratchet/<name>."
  }

  assert {
    condition     = module.monitoring[0].log_streams == { solo = "solo" }
    error_message = "The node has its own stream."
  }

  assert {
    condition     = strcontains(module.monitoring[0].node_policy_json["solo"], "arn:aws:logs:us-east-1:123456789012:log-group:/ratchet/orders:log-stream:solo")
    error_message = "The node's monitoring policy names its own stream."
  }

  assert {
    condition     = output.monitoring.alarm_names["solo"] == { attached-ebs = "ratchet-orders-solo-attached-ebs", certificate = "ratchet-orders-solo-certificate", instance-status = "ratchet-orders-solo-instance-status", system-status = "ratchet-orders-solo-system-status" }
    error_message = "The node has its status check alarms and its certificate alarm."
  }
}

run "monitoring_on_with_a_node_held_back" {
  command = plan

  variables {
    monitoring = {}
    nodes = {
      solo = { subnet_id = "subnet-0123456789abcdef0", role = "standalone", monitoring = false }
    }
  }

  override_data {
    target = module.monitoring[0].data.aws_caller_identity.current
    values = { account_id = "123456789012" }
  }

  assert {
    condition     = length(module.monitoring[0].log_streams) == 0 && length(module.monitoring[0].node_policy_json) == 0
    error_message = "A node with monitoring = false gets no stream and no policy."
  }

  assert {
    condition     = keys(output.monitoring.alarm_names["solo"]) == ["attached-ebs", "instance-status", "system-status"]
    error_message = "A node held back keeps its status check alarms, and has no certificate alarm."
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
      ratchet-2 = { subnet_id = "subnet-0cccccccccccccccc", instance_type = "m7g.xlarge", server_version = "v0.2.0-rc.1" }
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
    condition = output.server_versions == {
      ratchet-0 = "v0.1.0", ratchet-1 = "v0.1.0", ratchet-2 = "v0.2.0-rc.1", replica-0 = "v0.1.0"
    }
    error_message = "A node's own server_version overrides the cluster's, for a rolling upgrade."
  }

  assert {
    condition     = length(module.node) == 4 && strcontains(output.rr_conf["replica-0"], "server_role = clustered")
    error_message = "One ec2_node per node; a read replica runs as server_role = clustered, since the server refuses read_replica."
  }
}

run "backup_is_off_by_default" {
  command = plan

  assert {
    condition     = length(module.backup) == 0 && output.backup == null
    error_message = "Backup must be off unless asked for."
  }
}

run "backup_on" {
  command = plan

  variables {
    backup      = { retain_count = 30, cross_region_copy = { region = "us-west-2" } }
    data_volume = { kms_key_arn = "arn:aws:kms:us-east-1:123456789012:key/aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee" }
  }

  assert {
    condition     = output.backup.target_tags == { "ratchet:cluster" = "orders", "ratchet:volume" = "data" }
    error_message = "The policy targets the cluster's data volumes."
  }

  assert {
    condition     = module.backup[0].kms_key_arns == tolist(["arn:aws:kms:us-east-1:123456789012:key/aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"])
    error_message = "The role gets the data volumes' key; a copy with no key of its own adds none."
  }
}

run "standalone_node_restores" {
  command = plan

  variables {
    nodes = {
      solo = { subnet_id = "subnet-0123456789abcdef0", role = "standalone", restore_snapshot_id = "snap-0123456789abcdef0" }
    }
  }

  assert {
    condition     = length(module.node) == 1
    error_message = "A standalone node may be restored from a snapshot."
  }
}

run "refuses_restoring_without_a_final_snapshot" {
  command = plan

  variables {
    final_snapshot = false
    nodes = {
      solo = { subnet_id = "subnet-0123456789abcdef0", role = "standalone", restore_snapshot_id = "snap-0123456789abcdef0" }
    }
  }

  expect_failures = [var.nodes]
}

run "refuses_restoring_a_clustered_node" {
  command = plan

  variables {
    nodes = {
      ratchet-0 = { subnet_id = "subnet-0aaaaaaaaaaaaaaaa", restore_snapshot_id = "snap-0123456789abcdef0" }
      ratchet-1 = { subnet_id = "subnet-0bbbbbbbbbbbbbbbb" }
      ratchet-2 = { subnet_id = "subnet-0cccccccccccccccc" }
    }
  }

  expect_failures = [var.nodes]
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

run "a_mirror_and_a_v_prefixed_version" {
  command = plan

  variables {
    server_version   = "v0.1.0-rc.1"
    image_repository = "123456789012.dkr.ecr.us-east-1.amazonaws.com/ghcr/ratchet-relay/ratchet-server"
  }

  assert {
    condition     = output.images["solo"] == "123456789012.dkr.ecr.us-east-1.amazonaws.com/ghcr/ratchet-relay/ratchet-server:v0.1.0-rc.1"
    error_message = "The image is the mirror's, with the version written once with its v."
  }
}

run "refuses_latest" {
  command = plan

  variables {
    server_version = "latest"
  }

  expect_failures = [var.server_version]
}

run "refuses_a_partial_version" {
  command = plan

  variables {
    server_version = "0.1"
  }

  expect_failures = [var.server_version]
}

run "refuses_a_full_image_as_the_version" {
  command = plan

  variables {
    server_version = "ghcr.io/ratchet-relay/ratchet-server:v0.1.0"
  }

  expect_failures = [var.server_version]
}

run "refuses_a_repository_with_a_tag" {
  command = plan

  variables {
    image_repository = "ghcr.io/ratchet-relay/ratchet-server:v0.1.0"
  }

  expect_failures = [var.image_repository]
}

run "refuses_a_bad_node_version" {
  command = plan

  variables {
    nodes = { solo = { subnet_id = "subnet-0aaaaaaaaaaaaaaaa", role = "standalone", server_version = "next" } }
  }

  expect_failures = [var.nodes]
}
