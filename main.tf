# A Ratchet Relay cluster on EC2: the names (dns), the identities (pki), the security group and
# one ec2_node per node, with optional monitoring and backup. Founding the cluster is a step after
# apply: see the README.

locals {
  monitor = var.monitor_client == null ? [] : [var.monitor_client]

  # A release version, as its tag is written with or without the v: 1.2.3, or 1.2.3-rc.1.
  version_pattern = "^v?[0-9]+\\.[0-9]+\\.[0-9]+(-[0-9A-Za-z][0-9A-Za-z.-]*)?$"
  server_versions = { for k, n in var.nodes : k => "v${trimprefix(coalesce(n.server_version, var.server_version), "v")}" }
  images          = { for k, v in local.server_versions : k => "${var.image_repository}:${v}" }

  # The nodes that ship their log and publish their certificate metric: from the variables
  # alone, so the log streams can be made before the instances that write them.
  reporting_nodes = var.monitoring == null ? [] : sort([for k, n in var.nodes : k if n.monitoring])
}

module "dns" {
  source = "./modules/dns"

  zone_name   = var.zone_name
  create_zone = var.create_zone
  zone_id     = var.zone_id
  vpc_ids     = [var.vpc_id]
  node_names  = keys(var.nodes)
  records     = { for k, n in module.node : k => [n.private_ip] }
  tags        = var.tags
}

module "pki" {
  source = "./modules/pki"

  name                    = var.name
  trust_domain            = var.trust_domain
  nodes                   = module.dns.fqdns
  port                    = var.port
  clients                 = var.clients
  node_readable_clients   = local.monitor
  node_ca                 = var.node_ca
  client_ca               = var.client_ca
  signed_certificates     = var.signed_certificates
  ca_key_readers          = var.ca_key_readers
  create_kms_key          = var.create_kms_key
  kms_key_arn             = var.kms_key_arn
  recovery_window_in_days = var.recovery_window_in_days
  tags                    = var.tags
}

module "security_groups" {
  source = "./modules/security_groups"

  name                      = var.name
  vpc_id                    = var.vpc_id
  port                      = var.port
  client_cidr_blocks        = var.client_cidr_blocks
  client_security_group_ids = var.client_security_group_ids
  egress_cidr_blocks        = var.egress_cidr_blocks
  tags                      = var.tags
}

module "node" {
  source   = "./modules/ec2_node"
  for_each = var.nodes

  name               = var.name
  node_name          = each.key
  host               = module.dns.fqdns[each.key]
  port               = var.port
  role               = each.value.role
  image              = local.images[each.key]
  subnet_id          = each.value.subnet_id
  private_ip         = each.value.private_ip
  security_group_ids = [module.security_groups.security_group_id]
  instance_type      = coalesce(each.value.instance_type, var.instance_type)
  ami_id             = var.ami_id
  data_volume        = var.data_volume
  final_snapshot     = var.final_snapshot

  restore_snapshot_id = each.value.restore_snapshot_id
  enable_ssm          = var.enable_ssm
  node_policy_json    = module.pki.node_policy_json[each.key]
  admin_principal     = var.admin_client == null ? "" : var.clients[var.admin_client]
  settings            = var.settings
  log_level           = var.log_level
  tags                = var.tags

  secret_arns = merge(module.pki.node_secret_arns[each.key], {
    nodes_ca_cert   = module.pki.ca_cert_secret_arns["nodes"]
    clients_ca_cert = module.pki.ca_cert_secret_arns["clients"]
  })
  monitor_secret_arns = var.monitor_client == null ? null : module.pki.client_secret_arns[var.monitor_client]

  monitoring = contains(local.reporting_nodes, each.key) ? {
    log_group        = module.monitoring[0].log_group_name
    log_stream       = module.monitoring[0].log_streams[each.key]
    metric_namespace = module.monitoring[0].metric_namespace
    policy_json      = module.monitoring[0].node_policy_json[each.key]
  } : null
}

module "backup" {
  source = "./modules/backup"
  count  = var.backup == null ? 0 : 1

  name              = var.name
  schedule          = var.backup.schedule
  retain_count      = var.backup.retain_count
  cross_region_copy = var.backup.cross_region_copy
  kms_key_arns = compact([
    var.data_volume.kms_key_arn,
    try(var.backup.cross_region_copy.kms_key_arn, null),
  ])
  tags = var.tags
}

module "monitoring" {
  source = "./modules/monitoring"
  count  = var.monitoring == null ? 0 : 1

  name                  = var.name
  nodes                 = { for k, n in module.node : k => { instance_id = n.instance_id } }
  reporting_nodes       = local.reporting_nodes
  log_retention_days    = var.monitoring.log_retention_days
  alarm_topic_arn       = var.monitoring.alarm_topic_arn
  kms_key_arn           = var.monitoring.kms_key_arn
  certificate_days_left = var.monitoring.certificate_days_left
  certificates_to_sign  = module.pki.certificates_to_sign
  tags                  = var.tags
}
