# Plan-only tests of the monitoring module: names, the alarms made per node, the IAM and KMS
# statements. The real AWS provider with fake credentials, so that the policy documents are
# rendered as they will be; the one data source that calls AWS is overridden.

provider "aws" {
  region                      = "us-east-1"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
}

override_data {
  target = data.aws_caller_identity.current
  values = { account_id = "123456789012" }
}

variables {
  name = "orders"
  nodes = {
    ratchet-0 = { instance_id = "i-00000000000000000" }
    ratchet-1 = { instance_id = "i-11111111111111111" }
    replica-0 = { instance_id = "i-22222222222222222" }
  }
  reporting_nodes = ["ratchet-0", "ratchet-1"]
}

run "names_and_alarms" {
  command = plan

  assert {
    condition     = aws_cloudwatch_log_group.this.name == "/ratchet/orders" && aws_cloudwatch_log_group.this.retention_in_days == 90
    error_message = "The log group is /ratchet/<name>, kept 90 days by default."
  }

  assert {
    condition     = toset(keys(aws_cloudwatch_log_stream.node)) == toset(["ratchet-0", "ratchet-1"]) && aws_cloudwatch_log_stream.node["ratchet-0"].name == "ratchet-0"
    error_message = "Each reporting node, and only those, has a stream named after it."
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.status) == 9 && length(aws_cloudwatch_metric_alarm.certificate) == 2
    error_message = "Every node has 3 status check alarms; each reporting node a certificate alarm too."
  }

  assert {
    condition = (
      aws_cloudwatch_metric_alarm.status["replica-0/system-status"].alarm_name == "ratchet-orders-replica-0-system-status" &&
      aws_cloudwatch_metric_alarm.status["replica-0/system-status"].metric_name == "StatusCheckFailed_System" &&
      aws_cloudwatch_metric_alarm.status["replica-0/instance-status"].metric_name == "StatusCheckFailed_Instance" &&
      aws_cloudwatch_metric_alarm.status["replica-0/attached-ebs"].metric_name == "StatusCheckFailed_AttachedEBS" &&
      aws_cloudwatch_metric_alarm.status["replica-0/attached-ebs"].dimensions == tomap({ InstanceId = "i-22222222222222222" })
    )
    error_message = "The status check alarms are named ratchet-<name>-<node>-<check> and watch the node's instance."
  }

  assert {
    condition = (
      aws_cloudwatch_metric_alarm.certificate["ratchet-1"].alarm_name == "ratchet-orders-ratchet-1-certificate" &&
      aws_cloudwatch_metric_alarm.certificate["ratchet-1"].namespace == "Ratchet" &&
      aws_cloudwatch_metric_alarm.certificate["ratchet-1"].metric_name == "CertificateDaysLeft" &&
      aws_cloudwatch_metric_alarm.certificate["ratchet-1"].dimensions == tomap({ Cluster = "orders", Node = "ratchet-1" }) &&
      aws_cloudwatch_metric_alarm.certificate["ratchet-1"].comparison_operator == "LessThanThreshold" &&
      aws_cloudwatch_metric_alarm.certificate["ratchet-1"].threshold == 30 &&
      aws_cloudwatch_metric_alarm.certificate["ratchet-1"].treat_missing_data == "breaching"
    )
    error_message = "The certificate alarm reads the node's CertificateDaysLeft, below 30 days, and counts a missing report."
  }

  assert {
    condition     = output.metric_namespace == aws_cloudwatch_metric_alarm.certificate["ratchet-0"].namespace
    error_message = "The nodes publish in the namespace that the alarm reads."
  }

  assert {
    condition     = keys(output.alarm_names["replica-0"]) == ["attached-ebs", "instance-status", "system-status"] && output.alarm_names["ratchet-0"]["certificate"] == "ratchet-orders-ratchet-0-certificate"
    error_message = "alarm_names gives each node's alarms, with a certificate alarm only for a reporting node."
  }

  assert {
    condition     = length(aws_sns_topic.alarms) == 1 && aws_sns_topic.alarms[0].name == "ratchet-orders-alarms"
    error_message = "With no topic given, one is made: ratchet-<name>-alarms."
  }

  assert {
    condition     = length(aws_kms_key.this) == 1 && aws_kms_alias.this[0].name == "alias/ratchet-orders-monitoring" && aws_kms_key.this[0].enable_key_rotation
    error_message = "With no key given, one is made, rotated, with alias/ratchet-<name>-monitoring."
  }
}

run "node_policy_is_its_own_stream_and_the_namespace" {
  command = plan

  assert {
    condition     = toset(keys(output.node_policy_json)) == toset(["ratchet-0", "ratchet-1"])
    error_message = "Only the reporting nodes get a policy."
  }

  assert {
    condition = jsondecode(output.node_policy_json["ratchet-0"]).Statement == [
      {
        Sid      = "OwnLogStream"
        Effect   = "Allow"
        Action   = "logs:PutLogEvents"
        Resource = "arn:aws:logs:us-east-1:123456789012:log-group:/ratchet/orders:log-stream:ratchet-0"
      },
      {
        Sid       = "CertificateMetric"
        Effect    = "Allow"
        Action    = "cloudwatch:PutMetricData"
        Resource  = "*"
        Condition = { StringEquals = { "cloudwatch:namespace" = "Ratchet" } }
      },
    ]
    error_message = "A node may put log events on its stream only, and metrics in the Ratchet namespace only: no CreateLogStream, nothing else."
  }
}

run "key_policy_lets_logs_and_alarms_in" {
  command = plan

  assert {
    condition = one([
      for s in jsondecode(data.aws_iam_policy_document.kms[0].json).Statement : s
      if s.Sid == "LogGroup"
      ]).Principal == { Service = "logs.us-east-1.amazonaws.com" } && one([
      for s in jsondecode(data.aws_iam_policy_document.kms[0].json).Statement : s
      if s.Sid == "LogGroup"
    ]).Condition == { ArnEquals = { "kms:EncryptionContext:aws:logs:arn" = "arn:aws:logs:us-east-1:123456789012:log-group:/ratchet/orders" } }
    error_message = "CloudWatch Logs may use the key for this log group only."
  }

  assert {
    condition = one([
      for s in jsondecode(data.aws_iam_policy_document.kms[0].json).Statement : s
      if s.Sid == "AlarmsToTopic"
    ]).Principal == { Service = "cloudwatch.amazonaws.com" }
    error_message = "CloudWatch alarms may use the key, to publish to the encrypted topic."
  }
}

run "given_topic_and_key" {
  command = plan

  variables {
    alarm_topic_arn       = "arn:aws:sns:us-east-1:123456789012:oncall"
    kms_key_arn           = "arn:aws:kms:us-east-1:123456789012:key/11111111-2222-3333-4444-555555555555"
    log_retention_days    = 365
    certificate_days_left = 45
  }

  assert {
    condition     = length(aws_sns_topic.alarms) == 0 && length(aws_kms_key.this) == 0 && length(aws_kms_alias.this) == 0
    error_message = "A given topic and key are used, not made."
  }

  assert {
    condition = alltrue([
      for a in concat(values(aws_cloudwatch_metric_alarm.status), values(aws_cloudwatch_metric_alarm.certificate)) :
      a.alarm_actions == toset(["arn:aws:sns:us-east-1:123456789012:oncall"]) && a.ok_actions == toset(["arn:aws:sns:us-east-1:123456789012:oncall"])
    ])
    error_message = "Every alarm notifies the given topic, into alarm and back."
  }

  assert {
    condition     = aws_cloudwatch_log_group.this.kms_key_id == var.kms_key_arn && aws_cloudwatch_log_group.this.retention_in_days == 365
    error_message = "The log group uses the given key and retention."
  }

  assert {
    condition     = aws_cloudwatch_metric_alarm.certificate["ratchet-0"].threshold == 45
    error_message = "certificate_days_left sets the certificate alarm's threshold."
  }
}

run "no_reporting_nodes" {
  command = plan

  variables {
    reporting_nodes = []
  }

  assert {
    condition     = length(aws_cloudwatch_log_stream.node) == 0 && length(aws_cloudwatch_metric_alarm.certificate) == 0 && length(aws_cloudwatch_metric_alarm.status) == 9
    error_message = "With no reporting node, there are no streams or certificate alarms, and the status check alarms stay."
  }
}

run "certificates_to_sign_warns" {
  command = plan

  variables {
    certificates_to_sign = ["client/admin", "node/ratchet-0"]
  }

  expect_failures = [check.certificates_to_sign]
}

run "a_retention_cloudwatch_does_not_allow_is_refused" {
  command = plan

  variables {
    log_retention_days = 45
  }

  expect_failures = [var.log_retention_days]
}
