# Scheduled snapshots of the cluster's data volumes: a Data Lifecycle Manager policy that targets
# the volumes tagged ratchet:cluster = <name> and ratchet:volume = data. A snapshot is
# crash-consistent, as after a power cut, and a node recovers from one; its whole data directory
# is on that volume. A snapshot is encrypted like its volume. See the README before a restore:
# only a standalone node may be restored from one.

data "aws_partition" "current" {}

locals {
  partition = data.aws_partition.current.partition

  target_tags = { "ratchet:cluster" = var.name, "ratchet:volume" = "data" }
  tags        = merge(var.tags, { "ratchet:cluster" = var.name })
}

# ---------------------------------------------------------------------------------------------
# The role that DLM takes to snapshot the volumes and delete old snapshots.

data "aws_iam_policy_document" "assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["dlm.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "dlm" {
  name_prefix        = "ratchet-backup-"
  description        = "Ratchet Relay ${var.name}: snapshots of the data volumes"
  assume_role_policy = data.aws_iam_policy_document.assume.json
  tags               = local.tags
}

resource "aws_iam_role_policy_attachment" "dlm" {
  role       = aws_iam_role.dlm.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/service-role/AWSDataLifecycleManagerServiceRole"
}

# A volume or a copy under a customer managed key: DLM uses the key through grants.
data "aws_iam_policy_document" "kms" {
  count = length(var.kms_key_arns) > 0 ? 1 : 0

  statement {
    sid       = "Grants"
    actions   = ["kms:CreateGrant", "kms:ListGrants", "kms:RevokeGrant"]
    resources = var.kms_key_arns

    condition {
      test     = "Bool"
      variable = "kms:GrantIsForAWSResource"
      values   = ["true"]
    }
  }

  statement {
    sid       = "Use"
    actions   = ["kms:Encrypt", "kms:Decrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:DescribeKey"]
    resources = var.kms_key_arns
  }
}

resource "aws_iam_role_policy" "kms" {
  count = length(var.kms_key_arns) > 0 ? 1 : 0

  name   = "ratchet-backup-kms"
  role   = aws_iam_role.dlm.id
  policy = data.aws_iam_policy_document.kms[0].json
}

# ---------------------------------------------------------------------------------------------
# The policy.

resource "aws_dlm_lifecycle_policy" "data" {
  description        = "Ratchet Relay ${var.name} data volumes"
  execution_role_arn = aws_iam_role.dlm.arn
  state              = "ENABLED"
  tags               = local.tags

  policy_details {
    policy_type    = "EBS_SNAPSHOT_MANAGEMENT"
    resource_types = ["VOLUME"]
    target_tags    = local.target_tags

    schedule {
      name      = "ratchet-${var.name}"
      copy_tags = true
      tags_to_add = {
        "ratchet:snapshot" = "scheduled"
      }

      create_rule {
        cron_expression = var.schedule.cron_expression
        interval        = var.schedule.cron_expression == null ? var.schedule.interval_hours : null
        interval_unit   = var.schedule.cron_expression == null ? "HOURS" : null
        times           = var.schedule.cron_expression == null ? [var.schedule.start_time] : null
      }

      retain_rule {
        count = var.retain_count
      }

      dynamic "cross_region_copy_rule" {
        for_each = var.cross_region_copy == null ? [] : [var.cross_region_copy]
        iterator = c

        content {
          target    = c.value.region
          encrypted = true
          cmk_arn   = c.value.kms_key_arn
          copy_tags = true

          retain_rule {
            interval      = c.value.retain_days
            interval_unit = "DAYS"
          }
        }
      }
    }
  }

  depends_on = [aws_iam_role_policy_attachment.dlm, aws_iam_role_policy.kms]
}
