# Monitoring of a cluster: the server log in CloudWatch Logs, alarms on each node's status checks
# and on its certificates, and an SNS topic that every alarm notifies. The nodes do their part
# through ec2_node's monitoring variable: Docker's awslogs driver writes each node's log to its
# stream here, and a timer publishes the days left on the certificate the server presents.

data "aws_caller_identity" "current" {}

data "aws_partition" "current" {}

data "aws_region" "current" {}

locals {
  account   = data.aws_caller_identity.current.account_id
  partition = data.aws_partition.current.partition
  region    = data.aws_region.current.region

  log_group_name = "/ratchet/${var.name}"
  # Built rather than read from the log group, which needs the key first.
  log_group_arn = "arn:${local.partition}:logs:${local.region}:${local.account}:log-group:${local.log_group_name}"

  kms_key_arn     = var.kms_key_arn == null ? aws_kms_key.this[0].arn : var.kms_key_arn
  alarm_topic_arn = var.alarm_topic_arn == null ? aws_sns_topic.alarms[0].arn : var.alarm_topic_arn

  # The node's certificate metric: what ec2_node's timer publishes, and what the alarm reads.
  metric_namespace = "Ratchet"
  metric_name      = "CertificateDaysLeft"

  # Each node's status checks: AWS/EC2 metrics of its instance, 0 or 1 a minute. AttachedEBS
  # covers the data volume (and the root volume), on Nitro instances only.
  status_checks = {
    system-status   = { metric = "StatusCheckFailed_System", what = "the AWS systems that the instance runs on fail their status check: AWS fixes it, or stop and start the instance to move it" }
    instance-status = { metric = "StatusCheckFailed_Instance", what = "the instance fails its status check: its operating system does not answer, for example out of memory or a full disk" }
    attached-ebs    = { metric = "StatusCheckFailed_AttachedEBS", what = "an attached EBS volume, such as the data volume, fails its status check: its I/O has stalled" }
  }
  node_checks = merge([
    for k, n in var.nodes : {
      for c, s in local.status_checks : "${k}/${c}" => merge(s, { node = k, check = c, instance_id = n.instance_id })
    }
  ]...)

  tags = merge(var.tags, { "ratchet:cluster" = var.name })
}

# ---------------------------------------------------------------------------------------------
# KMS key of the log group and the topic, unless one is given.

data "aws_iam_policy_document" "kms" {
  count = var.kms_key_arn == null ? 1 : 0

  # The account's IAM policies decide who else may use the key, as in a key's default policy.
  statement {
    sid       = "Account"
    actions   = ["kms:*"]
    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = ["arn:${local.partition}:iam::${local.account}:root"]
    }
  }

  statement {
    sid       = "LogGroup"
    actions   = ["kms:Encrypt*", "kms:Decrypt*", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:Describe*"]
    resources = ["*"]

    principals {
      type        = "Service"
      identifiers = ["logs.${local.region}.amazonaws.com"]
    }

    condition {
      test     = "ArnEquals"
      variable = "kms:EncryptionContext:aws:logs:arn"
      values   = [local.log_group_arn]
    }
  }

  # A CloudWatch alarm publishes to an encrypted topic with the alarm service's own access to
  # the key.
  statement {
    sid       = "AlarmsToTopic"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey*"]
    resources = ["*"]

    principals {
      type        = "Service"
      identifiers = ["cloudwatch.amazonaws.com"]
    }
  }
}

resource "aws_kms_key" "this" {
  count = var.kms_key_arn == null ? 1 : 0

  description             = "Ratchet Relay ${var.name}: server log and alarm notifications"
  enable_key_rotation     = true
  deletion_window_in_days = 30
  policy                  = data.aws_iam_policy_document.kms[0].json
  tags                    = local.tags
}

resource "aws_kms_alias" "this" {
  count = var.kms_key_arn == null ? 1 : 0

  name          = "alias/ratchet-${var.name}-monitoring"
  target_key_id = aws_kms_key.this[0].key_id
}

# ---------------------------------------------------------------------------------------------
# The server log: one stream per reporting node, made here so that a node needs no right to make
# one (Docker runs with awslogs-create-stream=false).

resource "aws_cloudwatch_log_group" "this" {
  name              = local.log_group_name
  retention_in_days = var.log_retention_days
  kms_key_id        = local.kms_key_arn
  tags              = local.tags
}

resource "aws_cloudwatch_log_stream" "node" {
  for_each = var.reporting_nodes

  name           = each.key
  log_group_name = aws_cloudwatch_log_group.this.name
}

# What a reporting node may do: write its own stream, and publish metrics in the Ratchet
# namespace. PutMetricData has no resource to scope it to; the namespace is the only limit. The
# stream's ARN is built, so the policy is known at plan; the node waits for the stream through
# the log_streams output that its bootstrap reads.
data "aws_iam_policy_document" "node" {
  for_each = var.reporting_nodes

  statement {
    sid       = "OwnLogStream"
    actions   = ["logs:PutLogEvents"]
    resources = ["${local.log_group_arn}:log-stream:${each.key}"]
  }

  statement {
    sid       = "CertificateMetric"
    actions   = ["cloudwatch:PutMetricData"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "cloudwatch:namespace"
      values   = [local.metric_namespace]
    }
  }
}

# ---------------------------------------------------------------------------------------------
# Notifications.

resource "aws_sns_topic" "alarms" {
  count = var.alarm_topic_arn == null ? 1 : 0

  name              = "ratchet-${var.name}-alarms"
  kms_master_key_id = local.kms_key_arn
  tags              = local.tags
}

# ---------------------------------------------------------------------------------------------
# Alarms. Each notifies the topic when it goes into alarm and when it recovers. A replaced
# instance updates its node's alarms in place, on the apply that replaces it.

resource "aws_cloudwatch_metric_alarm" "status" {
  for_each = local.node_checks

  alarm_name        = "ratchet-${var.name}-${each.value.node}-${each.value.check}"
  alarm_description = "Ratchet Relay ${var.name}, node ${each.value.node}: ${each.value.what}."

  namespace           = "AWS/EC2"
  metric_name         = each.value.metric
  dimensions          = { InstanceId = each.value.instance_id }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 2
  datapoints_to_alarm = 2
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 1
  # A stopped instance, or one being replaced, reports nothing: keep the last state.
  treat_missing_data = "missing"

  alarm_actions = [local.alarm_topic_arn]
  ok_actions    = [local.alarm_topic_arn]
  tags          = merge(local.tags, { "ratchet:node" = each.value.node })
}

# The node publishes every 15 minutes, and nothing while the server presents no certificate. An
# hour with no report counts as breaching: a node that has stopped reporting is a problem too.
resource "aws_cloudwatch_metric_alarm" "certificate" {
  for_each = var.reporting_nodes

  alarm_name        = "ratchet-${var.name}-${each.key}-certificate"
  alarm_description = "Ratchet Relay ${var.name}, node ${each.key}: the certificate it presents, or the node CA or client CA it holds, ends in less than ${var.certificate_days_left} days; or the node has not reported for 2 hours, because its server presents no certificate or the node is down. Renew (under an offline CA, sign certificates_to_sign), apply, then restart the node's server: sudo systemctl restart ratchet."

  namespace           = local.metric_namespace
  metric_name         = local.metric_name
  dimensions          = { Cluster = var.name, Node = each.key }
  statistic           = "Minimum"
  period              = 3600
  evaluation_periods  = 2
  datapoints_to_alarm = 2
  comparison_operator = "LessThanThreshold"
  threshold           = var.certificate_days_left
  treat_missing_data  = "breaching"

  alarm_actions = [local.alarm_topic_arn]
  ok_actions    = [local.alarm_topic_arn]
  tags          = merge(local.tags, { "ratchet:node" = each.key })
}

# Under an offline CA, nothing in AWS can sign: the operator must. Warn on every plan while
# something waits, as the node's certificate alarm cannot see a client's certificate.
check "certificates_to_sign" {
  assert {
    condition     = length(var.certificates_to_sign) == 0
    error_message = "Certificates wait to be signed under the offline CA: ${join(", ", var.certificates_to_sign)}. Sign them from certificate_requests and apply them in signed_certificates."
  }
}
