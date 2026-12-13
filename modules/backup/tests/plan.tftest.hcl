# Plan-only tests of the backup module: the policy's target tags, schedule, retention and copy,
# and the role's rights. The real AWS provider with fake credentials, so that the policy
# documents are rendered as they will be; nothing here calls AWS. moto has no Data Lifecycle
# Manager, so no test applies the policy.

provider "aws" {
  region                      = "us-east-1"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
}

variables {
  name = "orders"
}

run "defaults_snapshot_the_data_volumes_daily" {
  command = plan

  assert {
    condition     = aws_dlm_lifecycle_policy.data.policy_details[0].target_tags == tomap({ "ratchet:cluster" = "orders", "ratchet:volume" = "data" })
    error_message = "The policy targets the cluster's data volumes alone: ratchet:cluster and ratchet:volume = data, which root volumes lack."
  }

  assert {
    condition     = aws_dlm_lifecycle_policy.data.policy_details[0].resource_types == tolist(["VOLUME"]) && aws_dlm_lifecycle_policy.data.state == "ENABLED"
    error_message = "The policy snapshots volumes, one at a time, and is on."
  }

  assert {
    condition = (
      aws_dlm_lifecycle_policy.data.policy_details[0].schedule[0].create_rule[0].interval == 24 &&
      aws_dlm_lifecycle_policy.data.policy_details[0].schedule[0].create_rule[0].interval_unit == "HOURS" &&
      aws_dlm_lifecycle_policy.data.policy_details[0].schedule[0].create_rule[0].times == tolist(["03:00"]) &&
      aws_dlm_lifecycle_policy.data.policy_details[0].schedule[0].retain_rule[0].count == 14
    )
    error_message = "By default: a snapshot every 24 hours from 03:00 UTC, 14 kept."
  }

  assert {
    condition     = aws_dlm_lifecycle_policy.data.policy_details[0].schedule[0].copy_tags && aws_dlm_lifecycle_policy.data.policy_details[0].schedule[0].tags_to_add == tomap({ "ratchet:snapshot" = "scheduled" })
    error_message = "A snapshot carries its volume's tags (cluster, node, Name) and ratchet:snapshot = scheduled."
  }

  assert {
    condition     = length(aws_dlm_lifecycle_policy.data.policy_details[0].schedule[0].cross_region_copy_rule) == 0
    error_message = "No copy to another region unless asked for."
  }

  assert {
    condition     = aws_iam_role_policy_attachment.dlm.policy_arn == "arn:aws:iam::aws:policy/service-role/AWSDataLifecycleManagerServiceRole" && length(aws_iam_role_policy.kms) == 0
    error_message = "The role has DLM's managed policy, and no KMS rights while no customer managed key is used."
  }

  assert {
    condition     = jsondecode(data.aws_iam_policy_document.assume.json).Statement[0].Principal == { Service = "dlm.amazonaws.com" }
    error_message = "Only DLM may take the role."
  }
}

run "cron_schedule_retention_and_copy" {
  command = plan

  variables {
    schedule     = { cron_expression = "cron(0 3 ? * SUN *)" }
    retain_count = 8
    cross_region_copy = {
      region      = "us-west-2"
      retain_days = 30
      kms_key_arn = "arn:aws:kms:us-west-2:123456789012:key/11111111-2222-3333-4444-555555555555"
    }
  }

  assert {
    condition = (
      aws_dlm_lifecycle_policy.data.policy_details[0].schedule[0].create_rule[0].cron_expression == "cron(0 3 ? * SUN *)" &&
      aws_dlm_lifecycle_policy.data.policy_details[0].schedule[0].create_rule[0].interval == null &&
      aws_dlm_lifecycle_policy.data.policy_details[0].schedule[0].retain_rule[0].count == 8
    )
    error_message = "A cron expression replaces the interval and start time; retain_count sets the count kept."
  }

  assert {
    condition = anytrue([for r in aws_dlm_lifecycle_policy.data.policy_details[0].schedule[0].cross_region_copy_rule :
      r.target == "us-west-2" && r.encrypted && r.cmk_arn == var.cross_region_copy.kms_key_arn && r.copy_tags &&
    r.retain_rule[0].interval == 30 && r.retain_rule[0].interval_unit == "DAYS"])
    error_message = "Each snapshot is copied to the region, encrypted with the key given, and kept the days given."
  }
}

run "customer_managed_keys_get_grants" {
  command = plan

  variables {
    kms_key_arns = ["arn:aws:kms:us-east-1:123456789012:key/aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"]
  }

  assert {
    condition = jsondecode(data.aws_iam_policy_document.kms[0].json).Statement == [
      {
        Sid       = "Grants"
        Effect    = "Allow"
        Action    = ["kms:RevokeGrant", "kms:ListGrants", "kms:CreateGrant"]
        Resource  = "arn:aws:kms:us-east-1:123456789012:key/aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
        Condition = { Bool = { "kms:GrantIsForAWSResource" = "true" } }
      },
      {
        Sid      = "Use"
        Effect   = "Allow"
        Action   = ["kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:Encrypt", "kms:DescribeKey", "kms:Decrypt"]
        Resource = "arn:aws:kms:us-east-1:123456789012:key/aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
      },
    ]
    error_message = "The role may use the given keys, and grant them only to AWS resources: nothing else."
  }
}

run "refuses_an_interval_dlm_does_not_allow" {
  command = plan

  variables {
    schedule = { interval_hours = 5 }
  }

  expect_failures = [var.schedule]
}

run "refuses_a_start_time_that_is_not_hh_mm" {
  command = plan

  variables {
    schedule = { start_time = "3am" }
  }

  expect_failures = [var.schedule]
}

run "refuses_a_retain_count_of_zero" {
  command = plan

  variables {
    retain_count = 0
  }

  expect_failures = [var.retain_count]
}
