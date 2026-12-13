# One Ratchet Relay node. Its identity (host and port, in its certificate), its address (the
# network interface) and its data (the EBS volume) live outside the instance, so the instance can
# be replaced: a change to the bootstrap or the image replaces it, and the new one takes over the
# same interface and volume.

data "aws_region" "current" {}

data "aws_subnet" "this" {
  id = var.subnet_id
}

data "aws_ec2_instance_type" "this" {
  instance_type = var.instance_type
}

locals {
  arch = contains(data.aws_ec2_instance_type.this.supported_architectures, "arm64") ? "arm64" : "x86_64"
  zone = data.aws_subnet.this.availability_zone

  # rr.conf: what the module writes, then var.settings. Paths are those of the server image.
  # A read replica runs as clustered: the server takes no server_role = read_replica yet (it
  # refuses to start, ratchet-server server_role.c). found_cluster joins it with add-node
  # --read-only, so it never votes.
  base_settings = {
    server = {
      server_role = var.role == "standalone" ? "standalone" : "clustered"
      zone        = local.zone
      listen_addr = "0.0.0.0"
      listen_port = tostring(var.port)
      tls_cert    = "/etc/ratchet/tls/server.pem"
      tls_key     = "/etc/ratchet/tls/server.key"
      tls_ca      = "/etc/ratchet/tls/clients-ca.pem"
      peer_tls_ca = "/etc/ratchet/tls/nodes-ca.pem"
      pid_file    = ""
    }
    security = {
      file_encryption_enabled = "true"
      kek_path                = "/etc/ratchet/keys/kek.bin"
      admin_principal         = var.admin_principal
    }
    extensions = {
      extension_path = "/usr/lib/ratchet/extensions"
    }
    logging = {
      level  = var.log_level
      format = "json"
      file   = "stderr"
    }
  }
  section_order = concat(keys(local.base_settings), sort([for s in keys(var.settings) : s if !contains(keys(local.base_settings), s)]))
  settings      = { for s in local.section_order : s => merge(lookup(local.base_settings, s, {}), lookup(var.settings, s, {})) }
  rr_conf = join("\n\n", [
    for s in local.section_order : join("\n", concat(
      ["[${s}]"],
      [for k in sort(keys(local.settings[s])) : "${k} = ${local.settings[s][k]}"],
    ))
  ])

  # The server log: journald by default, or CloudWatch Logs through the monitoring module.
  # awslogs never makes the stream (the module does), and never blocks the server: past its
  # buffer, while CloudWatch cannot be reached, it drops lines that the journal still holds.
  log_driver = var.monitoring == null ? "--log-driver journald --log-opt tag=ratchet" : join(" ", [
    "--log-driver awslogs",
    "--log-opt awslogs-region=${data.aws_region.current.region}",
    "--log-opt awslogs-group=${var.monitoring.log_group}",
    "--log-opt awslogs-stream=${var.monitoring.log_stream}",
    "--log-opt awslogs-create-stream=false",
    "--log-opt mode=non-blocking",
    "--log-opt max-buffer-size=4m",
  ])

  bootstrap = templatefile("${path.module}/bootstrap.sh.tftpl", {
    region          = data.aws_region.current.region
    image           = var.image
    volume_serial   = replace(aws_ebs_volume.data.id, "-", "")
    node_cert       = var.secret_arns.cert
    node_key        = var.secret_arns.key
    kek             = var.secret_arns.kek
    nodes_ca_cert   = var.secret_arns.nodes_ca_cert
    clients_ca_cert = var.secret_arns.clients_ca_cert
    monitor_cert    = var.monitor_secret_arns == null ? "" : var.monitor_secret_arns.cert
    monitor_key     = var.monitor_secret_arns == null ? "" : var.monitor_secret_arns.key
    port            = var.port
    rr_conf         = local.rr_conf
    log_driver      = local.log_driver
    metric          = var.monitoring == null ? "" : var.monitoring.metric_namespace
    cluster         = var.name
    node_name       = var.node_name
    host            = var.host
  })

  tags = merge(var.tags, { "ratchet:cluster" = var.name, "ratchet:node" = var.node_name })
}

data "aws_ssm_parameter" "ami" {
  count = var.ami_id == null ? 1 : 0

  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-${local.arch}"
}

# ---------------------------------------------------------------------------------------------
# What outlives the instance: the address and the data.

resource "aws_network_interface" "this" {
  subnet_id       = var.subnet_id
  security_groups = var.security_group_ids
  private_ips     = var.private_ip == null ? null : [var.private_ip]
  description     = "Ratchet Relay ${var.host}"
  tags            = merge(local.tags, { Name = var.host })
}

# ratchet:volume = data marks it for the backup module's snapshots, which leave the root volume
# out. restore_snapshot_id makes a new volume from a snapshot, which replaces this one and the
# instance; once applied, dropping it changes nothing.
resource "aws_ebs_volume" "data" {
  availability_zone = local.zone
  snapshot_id       = var.restore_snapshot_id
  size              = var.data_volume.size_gib
  type              = var.data_volume.type
  iops              = contains(["gp3", "io1", "io2"], var.data_volume.type) ? var.data_volume.iops : null
  throughput        = var.data_volume.type == "gp3" ? var.data_volume.throughput : null
  encrypted         = true
  kms_key_id        = var.data_volume.kms_key_arn
  final_snapshot    = var.final_snapshot
  tags              = merge(local.tags, { Name = "${var.host} data", "ratchet:volume" = "data" })
}

# ---------------------------------------------------------------------------------------------
# What the node may do: read its secrets, write its log and certificate metric, and Session Manager.

data "aws_iam_policy_document" "assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "this" {
  name_prefix        = "ratchet-node-"
  description        = "Ratchet Relay node ${var.host}"
  assume_role_policy = data.aws_iam_policy_document.assume.json
  tags               = local.tags
}

resource "aws_iam_role_policy" "secrets" {
  name   = "ratchet-secrets"
  role   = aws_iam_role.this.id
  policy = var.node_policy_json
}

resource "aws_iam_role_policy" "monitoring" {
  count = var.monitoring == null ? 0 : 1

  name   = "ratchet-monitoring"
  role   = aws_iam_role.this.id
  policy = var.monitoring.policy_json
}

resource "aws_iam_role_policy_attachment" "ssm" {
  count = var.enable_ssm ? 1 : 0

  role       = aws_iam_role.this.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_partition" "current" {}

resource "aws_iam_instance_profile" "this" {
  name_prefix = "ratchet-node-"
  role        = aws_iam_role.this.name
  tags        = local.tags
}

# ---------------------------------------------------------------------------------------------
# The instance.

resource "aws_instance" "this" {
  ami                         = var.ami_id != null ? var.ami_id : data.aws_ssm_parameter.ami[0].insecure_value
  instance_type               = var.instance_type
  iam_instance_profile        = aws_iam_instance_profile.this.name
  user_data                   = local.bootstrap
  user_data_replace_on_change = true

  primary_network_interface {
    network_interface_id = aws_network_interface.this.id
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_size_gib
    encrypted             = true
    delete_on_termination = true
  }

  tags        = merge(local.tags, { Name = var.host })
  volume_tags = merge(local.tags, { Name = "${var.host} root" })

  lifecycle {
    # A newer AMI must not replace a running node. The next replacement takes it.
    # volume_tags tag the root volume at launch, when it is the only volume. Afterwards the
    # provider reads them from every attached volume, the data volume too, and an update would
    # strip the data volume's own tags, ratchet:volume among them, which the backup policy
    # selects by. New tags reach the root volume when the instance is next replaced.
    ignore_changes = [ami, volume_tags]
  }

  depends_on = [aws_iam_role_policy.secrets, aws_iam_role_policy.monitoring]
}

# Stop the instance before detaching, so the server shuts down cleanly when the instance is
# replaced or destroyed.
resource "aws_volume_attachment" "data" {
  device_name                    = "/dev/sdf"
  volume_id                      = aws_ebs_volume.data.id
  instance_id                    = aws_instance.this.id
  stop_instance_before_detaching = true
}
