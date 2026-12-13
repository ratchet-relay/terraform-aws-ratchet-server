# Tests with a mocked AWS provider: no AWS account needed. The bootstrap itself is
# checked by shellcheck in CI, and on a real instance only by the tests against AWS.

mock_provider "aws" {
  mock_data "aws_subnet" {
    defaults = {
      availability_zone = "us-east-1b"
    }
  }

  mock_data "aws_ec2_instance_type" {
    defaults = {
      supported_architectures = ["arm64"]
    }
  }

  mock_data "aws_ssm_parameter" {
    defaults = {
      insecure_value = "ami-0123456789abcdef0"
    }
  }

  mock_data "aws_region" {
    defaults = {
      region = "us-east-1"
    }
  }

  mock_data "aws_partition" {
    defaults = {
      partition = "aws"
    }
  }

  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }

  mock_resource "aws_ebs_volume" {
    defaults = {
      id = "vol-0123456789abcdef0"
    }
  }
}

variables {
  name               = "orders"
  node_name          = "ratchet-1"
  host               = "ratchet-1.mq.internal"
  image              = "ghcr.io/ratchet-relay/ratchet-server:v0.1.0"
  subnet_id          = "subnet-0123456789abcdef0"
  security_group_ids = ["sg-0123456789abcdef0"]
  node_policy_json   = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
  admin_principal    = "spiffe://example.org/rr/admin"
  secret_arns = {
    cert            = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/orders/node/ratchet-1/cert-AAAAAA"
    key             = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/orders/node/ratchet-1/key-BBBBBB"
    kek             = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/orders/node/ratchet-1/kek-CCCCCC"
    nodes_ca_cert   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/orders/ca/nodes/cert-DDDDDD"
    clients_ca_cert = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/orders/ca/clients/cert-EEEEEE"
  }
}

run "rr_conf_has_what_the_node_needs" {
  command = plan

  variables {
    settings = {
      storage        = { txlog_file_bytes = "512MB" }
      topic_defaults = { partitions = "4" }
    }
  }

  assert {
    condition = alltrue([for l in [
      "[server]", "server_role = clustered", "zone = us-east-1b", "listen_addr = 0.0.0.0",
      "listen_port = 7443", "tls_cert = /etc/ratchet/tls/server.pem",
      "tls_key = /etc/ratchet/tls/server.key", "tls_ca = /etc/ratchet/tls/clients-ca.pem",
      "peer_tls_ca = /etc/ratchet/tls/nodes-ca.pem", "file_encryption_enabled = true",
      "kek_path = /etc/ratchet/keys/kek.bin", "admin_principal = spiffe://example.org/rr/admin",
      "extension_path = /usr/lib/ratchet/extensions", "file = stderr", "format = json",
      "[storage]", "txlog_file_bytes = 512MB", "[topic_defaults]", "partitions = 4",
    ] : contains(split("\n", output.rr_conf), l)])
    error_message = "rr.conf lacks a setting: ${output.rr_conf}"
  }

  assert {
    condition     = output.availability_zone == "us-east-1b"
    error_message = "The node's zone must be its subnet's availability zone."
  }
}

# The server refuses server_role = read_replica at start: a read replica runs as clustered, and
# found_cluster joins it with add-node --read-only.
run "read_replica_runs_as_clustered" {
  command = plan

  variables {
    role = "read_replica"
  }

  assert {
    condition     = contains(split("\n", output.rr_conf), "server_role = clustered") && !strcontains(output.rr_conf, "read_replica")
    error_message = "A read replica must run with server_role = clustered: ${output.rr_conf}"
  }
}

run "a_section_is_written_once" {
  command = plan

  variables {
    settings = { server = { max_connections = "2048" } }
  }

  assert {
    condition     = length([for l in split("\n", output.rr_conf) : l if l == "[server]"]) == 1
    error_message = "A section that the module and settings both set must appear once."
  }

  assert {
    condition     = contains(split("\n", output.rr_conf), "max_connections = 2048")
    error_message = "A setting in a section that the module writes must be kept."
  }
}

run "bootstrap_holds_arns_not_secrets" {
  # The bootstrap names the data volume, known only once it is made: apply, against the mock,
  # in a state of its own so that the plans after it start from nothing.
  command   = apply
  state_key = "applied"

  assert {
    condition = alltrue([for a in values(var.secret_arns) :
    strcontains(output.bootstrap, "'${a}'")])
    error_message = "The bootstrap must fetch every secret by ARN."
  }

  assert {
    condition     = !strcontains(output.bootstrap, "PRIVATE KEY")
    error_message = "The bootstrap must hold no key."
  }

  assert {
    condition     = strcontains(output.bootstrap, "VOLUME_SERIAL='vol0123456789abcdef0'")
    error_message = "The bootstrap must find the data volume by its serial."
  }

  assert {
    condition     = strcontains(output.bootstrap, "ghcr.io/ratchet-relay/ratchet-server:v0.1.0")
    error_message = "The bootstrap must run the image given."
  }

  assert {
    condition     = !strcontains(output.bootstrap, "ratchet-health")
    error_message = "Without a monitor client there is no ratchet-health."
  }

  assert {
    condition = (strcontains(output.bootstrap, "--log-driver journald --log-opt tag=ratchet") &&
      !strcontains(output.bootstrap, "awslogs") && !strcontains(output.bootstrap, "ratchet-cert-metric") &&
    !strcontains(output.bootstrap, "openssl") && length(aws_iam_role_policy.monitoring) == 0)
    error_message = "Without monitoring, the log stays in the journal, nothing publishes a metric, and the role has no monitoring policy."
  }
}

run "monitoring_ships_the_log_and_publishes_the_certificate_metric" {
  # The bootstrap names the data volume, known only once it is made: apply, against the mock,
  # in a state of its own so that the plans after it start from nothing.
  command   = apply
  state_key = "applied"

  variables {
    monitoring = {
      log_group        = "/ratchet/orders"
      log_stream       = "ratchet-1"
      metric_namespace = "Ratchet"
      policy_json      = "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Allow\",\"Action\":\"logs:PutLogEvents\",\"Resource\":\"*\"}]}"
    }
  }

  assert {
    condition     = strcontains(output.bootstrap, "--ulimit nofile=65536:65536 --log-driver awslogs --log-opt awslogs-region=us-east-1 --log-opt awslogs-group=/ratchet/orders --log-opt awslogs-stream=ratchet-1 --log-opt awslogs-create-stream=false --log-opt mode=non-blocking --log-opt max-buffer-size=4m -v")
    error_message = "The server log goes to the node's own stream, which Docker must not try to make, and never blocks the server."
  }

  assert {
    condition = (strcontains(output.bootstrap, "retry dnf install -y docker openssl\n") &&
      strcontains(output.bootstrap, "openssl s_client -connect 127.0.0.1:7443 -servername 'ratchet-1.mq.internal'") &&
      strcontains(output.bootstrap, "--namespace 'Ratchet'") &&
      strcontains(output.bootstrap, "--dimensions 'Cluster=orders,Node=ratchet-1'") &&
    strcontains(output.bootstrap, "systemctl enable --now ratchet-cert-metric.timer"))
    error_message = "A timer must publish the days left on the certificate the node's listener presents, with the cluster and node as dimensions."
  }

  assert {
    condition     = length(aws_iam_role_policy.monitoring) == 1 && aws_iam_role_policy.monitoring[0].policy == var.monitoring.policy_json
    error_message = "The role must carry the monitoring module's policy for the node."
  }
}

run "monitor_client_adds_ratchet_health" {
  # The bootstrap names the data volume, known only once it is made: apply, against the mock,
  # in a state of its own so that the plans after it start from nothing.
  command   = apply
  state_key = "applied"

  variables {
    monitor_secret_arns = {
      cert = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/orders/client/monitor/cert-FFFFFF"
      key  = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/orders/client/monitor/key-GGGGGG"
    }
  }

  assert {
    condition = (strcontains(output.bootstrap, "/usr/local/bin/ratchet-health") &&
      strcontains(output.bootstrap, "'${var.monitor_secret_arns.key}'") &&
    strcontains(output.bootstrap, "rr_health --host=127.0.0.1 --port=7443 \\\n\t--cert=/etc/ratchet/monitor/cert.pem --key=/etc/ratchet/monitor/key.pem \\\n\t--ca=/etc/ratchet/tls/nodes-ca.pem \"$@\""))
    error_message = "A monitor client must add its cert, key and ratchet-health."
  }
}

run "instance_is_locked_down_and_replaced_on_change" {
  command = plan

  assert {
    condition     = aws_instance.this.metadata_options[0].http_tokens == "required"
    error_message = "IMDSv2 must be required."
  }

  assert {
    condition     = aws_instance.this.metadata_options[0].http_put_response_hop_limit == 1
    error_message = "IMDS must stay out of reach of the container (hop limit 1)."
  }

  assert {
    condition     = aws_instance.this.user_data_replace_on_change
    error_message = "A new bootstrap must replace the instance."
  }

  assert {
    condition     = aws_instance.this.root_block_device[0].encrypted && aws_ebs_volume.data.encrypted
    error_message = "Both volumes must be encrypted."
  }

  assert {
    condition     = aws_ebs_volume.data.availability_zone == "us-east-1b"
    error_message = "The data volume must be in the subnet's zone."
  }

  assert {
    condition     = aws_volume_attachment.data.stop_instance_before_detaching
    error_message = "The instance must stop before its data volume is detached."
  }

  assert {
    condition     = aws_instance.this.ami == "ami-0123456789abcdef0"
    error_message = "With no ami_id, the latest Amazon Linux 2023 is used."
  }

  assert {
    condition     = data.aws_ssm_parameter.ami[0].name == "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64"
    error_message = "A Graviton type takes the arm64 AMI."
  }

  assert {
    condition     = length(aws_iam_role_policy_attachment.ssm) == 1
    error_message = "Session Manager is on by default."
  }
}

run "data_volume_is_tagged_for_the_backup" {
  command = plan

  assert {
    condition     = aws_ebs_volume.data.tags["ratchet:volume"] == "data" && aws_ebs_volume.data.tags["ratchet:cluster"] == "orders"
    error_message = "The data volume carries ratchet:volume = data for the backup policy."
  }

  assert {
    condition     = !contains(keys(aws_instance.this.volume_tags), "ratchet:volume")
    error_message = "The root volume must not carry ratchet:volume, or the backup policy would snapshot it."
  }
}

run "standalone_node_restores_from_a_snapshot" {
  command = plan

  variables {
    role                = "standalone"
    restore_snapshot_id = "snap-0123456789abcdef0"
  }

  assert {
    condition     = aws_ebs_volume.data.snapshot_id == "snap-0123456789abcdef0"
    error_message = "restore_snapshot_id makes the data volume from the snapshot."
  }
}

run "refuses_restoring_a_clustered_node" {
  command = plan

  variables {
    restore_snapshot_id = "snap-0123456789abcdef0"
  }

  expect_failures = [var.restore_snapshot_id]
}

run "refuses_restoring_without_a_final_snapshot" {
  command = plan

  variables {
    role                = "standalone"
    restore_snapshot_id = "snap-0123456789abcdef0"
    final_snapshot      = false
  }

  expect_failures = [var.restore_snapshot_id]
}

run "x86_type_takes_the_x86_ami" {
  command = plan

  override_data {
    target = data.aws_ec2_instance_type.this
    values = { supported_architectures = ["i386", "x86_64"] }
  }

  variables {
    instance_type = "m7i.large"
  }

  assert {
    condition     = data.aws_ssm_parameter.ami[0].name == "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
    error_message = "An x86 type takes the x86_64 AMI."
  }
}

run "given_ami_skips_the_lookup" {
  command = plan

  variables {
    ami_id     = "ami-0fedcba9876543210"
    enable_ssm = false
  }

  assert {
    condition     = length(data.aws_ssm_parameter.ami) == 0 && aws_instance.this.ami == "ami-0fedcba9876543210"
    error_message = "A given AMI must be used without a lookup."
  }

  assert {
    condition     = length(aws_iam_role_policy_attachment.ssm) == 0
    error_message = "enable_ssm = false must not attach the SSM policy."
  }
}

run "io2_takes_the_given_iops" {
  command = plan

  variables {
    data_volume = { type = "io2", iops = 16000 }
  }

  assert {
    condition     = aws_ebs_volume.data.iops == 16000
    error_message = "io2 takes the given iops."
  }
}

run "refuses_latest" {
  command = plan

  variables {
    image = "ghcr.io/ratchet-relay/ratchet-server:latest"
  }

  expect_failures = [var.image]
}

run "refuses_an_image_without_a_tag" {
  command = plan

  variables {
    image = "ghcr.io/ratchet-relay/ratchet-server"
  }

  expect_failures = [var.image]
}

run "refuses_overriding_a_module_setting" {
  command = plan

  variables {
    settings = { security = { kek_path = "/tmp/kek.bin" } }
  }

  expect_failures = [var.settings]
}

run "refuses_a_log_group_that_would_split_the_command_line" {
  command = plan

  variables {
    monitoring = {
      log_group        = "/ratchet/orders --privileged"
      log_stream       = "ratchet-1"
      metric_namespace = "Ratchet"
      policy_json      = "{}"
    }
  }

  expect_failures = [var.monitoring]
}

run "refuses_a_newline_in_a_setting" {
  command = plan

  variables {
    settings = { storage = { fsync_policy = "every_commit\n[server]" } }
  }

  expect_failures = [var.settings]
}
