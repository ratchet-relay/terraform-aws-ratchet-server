# monitoring

The server log in CloudWatch Logs, alarms on each node and its certificates, and an SNS topic
that every alarm notifies. The root module makes it when `monitoring` is set.

| What | Where |
|------|-------|
| Server log | Log group `/ratchet/<name>`, one stream per node named after it, kept `log_retention_days` (90) |
| Status check alarms, every node | `ratchet-<name>-<node>-system-status`, `-instance-status`, `-attached-ebs`: the instance's `StatusCheckFailed_System`, `StatusCheckFailed_Instance` and `StatusCheckFailed_AttachedEBS` (Nitro only), failed for 2 minutes |
| Certificate alarm, every reporting node | `ratchet-<name>-<node>-certificate`: `Ratchet/CertificateDaysLeft` below `certificate_days_left` (30), or no report for 2 hours |
| Notifications | `ratchet-<name>-alarms`, or the topic in `alarm_topic_arn`: into alarm and back |
| KMS key | `alias/ratchet-<name>-monitoring`, or `kms_key_arn`: the log group and the topic made here |
| Offline CA | A plan warns while `certificates_to_sign` is not empty |

## Usage

The root module wires it; on its own:

```hcl
module "monitoring" {
  source = "./modules/monitoring"

  name                 = "orders"
  nodes                = { for k, n in module.node : k => { instance_id = n.instance_id } }
  reporting_nodes      = ["ratchet-0", "ratchet-1", "ratchet-2"]
  certificates_to_sign = module.pki.certificates_to_sign
}
```

Then give each reporting node its part through ec2_node's `monitoring`: `log_group_name`, its
stream from `log_streams`, `metric_namespace`, and its policy from `node_policy_json`. Take
`reporting_nodes` from your variables, never from the nodes' outputs: the nodes read their
streams from this module, so the streams must not wait for the instances.

Subscribe to `alarm_topic_arn`, for example with an email or a chat integration.

## Logs: Docker's awslogs driver

Each node's Docker writes the server log straight to its stream. `journalctl -u ratchet` keeps
working: the service runs `docker run` attached, and systemd keeps that output whatever the log
driver. The stream is made here, so a node may only `logs:PutLogEvents` on its own stream.
The driver never blocks the server: while CloudWatch Logs can't be reached, lines past a 4 MB
buffer are dropped from CloudWatch, though the journal keeps them.

The CloudWatch agent could read the journal instead (version 1.300070.0 and later) and catch up
after an outage, at the price of a second daemon on each node and wider permissions.

## Certificates: published by each node

Each node publishes the days left on the certificate that its server presents, read from its own
listener, or on the node CA or client CA it holds if one ends sooner. The node does it, not
Terraform, because at `v0.1.0-rc.1` a running server keeps its old certificate until it restarts
(ratchet-server issue 118): an apply that renews a certificate in Secrets Manager changes nothing
that clients see. A date published at apply would say the node is fine while it serves a
certificate about to end.

The alarm fires below `certificate_days_left`, 30 by default, the pki module's renewal window:

- Under a generated or brought CA, an apply in the window renews the certificate. A restart of
  the node's server (`sudo systemctl restart ratchet`) serves it, and the alarm clears.
- Under an offline CA, the certificate is in `certificates_to_sign` from then on: sign it, apply
  it, then restart the node.
- A node that has not reported for 2 hours is in alarm too: its server presents no certificate,
  or the node is down. A new node under an offline CA is in alarm until its certificate is
  signed and applied.

A client's certificate is not on any node, so no alarm watches it. Under an offline CA, a plan
warns while `certificates_to_sign` lists anything, clients included. Otherwise, watch
`certificate_expiry` for client certificates.

A node publishes with `cloudwatch:PutMetricData`, which no resource can scope: the policy
limits it to the `Ratchet` namespace.

## The KMS key

The key made here encrypts the log group and the topic. Its policy lets the account's IAM
policies decide, as a default key policy does, and adds CloudWatch Logs, for this log group alone,
and CloudWatch alarms, to publish to the encrypted topic. It is not the key of the secrets, so
neither service gets a way to the secrets.

A key given in `kms_key_arn` needs the same two statements; a topic given in `alarm_topic_arn`
needs a policy, and a key if encrypted, that let CloudWatch alarms publish to it.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.11 |
| aws | >= 6.0 |

## Providers

| Name | Version |
| ---- | ------- |
| aws | >= 6.0 |

## Resources

| Name | Type |
| ---- | ---- |
| [aws_cloudwatch_log_group.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_log_group) | resource |
| [aws_cloudwatch_log_stream.node](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_log_stream) | resource |
| [aws_cloudwatch_metric_alarm.certificate](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_metric_alarm) | resource |
| [aws_cloudwatch_metric_alarm.status](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_metric_alarm) | resource |
| [aws_kms_alias.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/kms_alias) | resource |
| [aws_kms_key.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/kms_key) | resource |
| [aws_sns_topic.alarms](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/sns_topic) | resource |
| [aws_caller_identity.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/caller_identity) | data source |
| [aws_iam_policy_document.kms](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.node](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_partition.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/partition) | data source |
| [aws_region.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/region) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| name | Name of the cluster. It names the log group (`/ratchet/<name>`), the topic, the KMS alias and the alarms. | `string` | n/a | yes |
| nodes | The nodes, by name: { instance\_id }, for their status check alarms. | ```map(object({ instance_id = string }))``` | n/a | yes |
| alarm\_topic\_arn | SNS topic that every alarm notifies, when it goes into alarm and when it recovers. null makes one: `ratchet-<name>-alarms`, encrypted with the KMS key. | `string` | `null` | no |
| certificate\_days\_left | Alarm when a reporting node's certificate, as the server presents it, or the node CA or the client CA it holds, has fewer days left than this. The default is the pki module's renewal window: from then on an apply renews (or certificates\_to\_sign lists) the certificate, and a restart serves the new one, which clears the alarm. | `number` | `30` | no |
| certificates\_to\_sign | The pki module's certificates\_to\_sign. A plan warns while it is not empty. | `list(string)` | `[]` | no |
| kms\_key\_arn | KMS key of the log group and of the topic made here. null makes one, `alias/ratchet-<name>-monitoring`, whose policy lets CloudWatch Logs use it for this log group and CloudWatch alarms publish to the topic. A key given here needs the same in its policy. It is a key of its own, not the key of the secrets: neither service needs a way to the secrets. | `string` | `null` | no |
| log\_retention\_days | Days to keep the server log in CloudWatch Logs: one of the values CloudWatch allows, or 0 to keep it forever. | `number` | `90` | no |
| reporting\_nodes | Names of the nodes that ship their log and publish their certificate's days left: each gets a log stream, an IAM policy (node\_policy\_json) and a certificate alarm. Give names known at plan, never taken from the nodes' outputs, so the streams can exist before the instances. Each should be in nodes, though this cannot be checked here: a check would tie the streams to the instances. | `set(string)` | `[]` | no |
| tags | Tags for every resource. | `map(string)` | `{}` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| alarm\_names | Alarms of each node, by node name: { system-status, instance-status, attached-ebs }, and certificate for a reporting node. |
| alarm\_topic\_arn | SNS topic that every alarm notifies: the one given, or the one made here. Subscribe to it. |
| kms\_key\_arn | KMS key of the log group and of the topic made here: the one given, or the one made here. |
| log\_group\_arn | ARN of the log group. |
| log\_group\_name | Log group of the server log: `/ratchet/<name>`, one stream per reporting node. |
| log\_streams | Log stream of each reporting node, by node name: the node's name. |
| metric\_namespace | CloudWatch namespace of the nodes' certificate metric, CertificateDaysLeft, with the dimensions Cluster and Node. |
| node\_policy\_json | IAM policy of each reporting node, by node name: write its own log stream, and publish metrics in metric\_namespace. Attach it to the node's role. |
<!-- END_TF_DOCS -->
