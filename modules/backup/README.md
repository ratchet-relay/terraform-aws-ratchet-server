# backup

Scheduled snapshots of every node's data volume: a Data Lifecycle Manager policy, and the IAM
role it runs as. The root module makes it when `backup` is set.

| What | Default |
|------|---------|
| Volumes | Those tagged `ratchet:cluster = <name>` and `ratchet:volume = data`: ec2_node tags each data volume, never a root volume |
| Schedule | Every `interval_hours` (24) from `start_time` (03:00 UTC), or a `cron_expression` |
| Retention | `retain_count` (14) snapshots of each volume |
| Copy to another region | `cross_region_copy = { region, retain_days, kms_key_arn }`, off by default |
| Encryption | A snapshot is encrypted like its volume; a copy with `kms_key_arn`, or that region's default EBS key |
| Tags | Each snapshot carries its volume's tags (`ratchet:cluster`, `ratchet:node`, `Name`) and `ratchet:snapshot = scheduled` |

A data volume outlives the node's instances, so its snapshots stay under the policy's retention
across instance replacements and upgrades.

## Usage

```hcl
module "backup" {
  source = "./modules/backup"

  name              = "orders"
  schedule          = { interval_hours = 12, start_time = "02:30" }
  retain_count      = 28
  cross_region_copy = { region = "us-west-2", retain_days = 30 }
}
```

If the data volumes use a customer managed key (`data_volume.kms_key_arn`), give it in
`kms_key_arns`, with `cross_region_copy.kms_key_arn` if set. The role gets the rights DLM needs
on them, and each key's policy must let the account's IAM policies grant them, as a default key
policy does. The root module passes both.

## What a snapshot is good for

A snapshot is crash-consistent: the node's whole data directory is on the one volume, and the
server recovers from the copy as from a power cut. It replays its log from the last checkpoint,
and needs the same KEK, which stays in Secrets Manager, and the same `host:port`.

**A standalone node** can be restored from one. Set `restore_snapshot_id` on the node (root
module: `nodes.<name>.restore_snapshot_id`) and apply:

1. Check that `final_snapshot` is on (the module refuses a restore without it), and that the
   snapshot is the one you mean: `aws ec2 describe-snapshots --filters
   Name=tag:ratchet:node,Values=<node>`.
2. Apply. The current data volume is deleted after its final snapshot, a new one is made from the
   snapshot, and the instance is replaced. The node keeps its address and its identity.
3. Leave `restore_snapshot_id` set, or drop it: once applied, dropping it changes nothing.

The server does not notice that its data went back in time, and clients do:

- **Lost messages:** messages acknowledged after the snapshot are gone.
- **Reused numbers:** sequence numbers and offsets after the snapshot are given out again.
- **Repeated deliveries:** consumers receive messages again.
- **Retries accepted as new:** a publisher's retry of a lost message is accepted as a new one.
- **Transactions:** those decided after the snapshot come back as prepared, or are gone.

Tell the clients' owners before you restore.

**A clustered node must not be restored from a snapshot.** At ratchet-server 860412c a node that
comes back with an older copy of its data is not detected. Its earlier acknowledgements may have
counted toward entries it no longer holds, so a leader change can lose committed entries. A node
rolled back far enough is stuck: it needs a snapshot from the leader, and refuses one because it
holds data. The modules refuse `restore_snapshot_id` on a clustered node. Repair a clustered node
from its peers instead:

1. `rr_cluster drop-node` for the node.
2. Stop it, and delete its data: everything under `/var/lib/ratchet`, or give it a new, empty
   data volume.
3. Start it, and `rr_cluster add-node` it. It copies the data from its peers.

**A whole cluster cannot be restored from these snapshots either.** The nodes' snapshots are taken
moments apart, and a node whose copy is ahead of the others then crash-loops or silently disagrees
with the log. The server has no way yet to found a cluster from one node's copy.
[ratchet-server issue 138](https://github.com/ratchet-relay/ratchet-server/issues/138) asks for
both. Until it is fixed, the snapshots of a cluster are for a last resort, such as reading data
off a copy; a clustered node's redundancy is its peers.

## Testing

moto has no Data Lifecycle Manager, so the policy is tested by plan only: its target tags,
schedule, retention, copy and the role's rights. The integration tests restore a standalone node
from a snapshot against moto. A snapshot that DLM makes, and a restore in AWS, wait for the tests
against AWS.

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
| [aws_dlm_lifecycle_policy.data](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/dlm_lifecycle_policy) | resource |
| [aws_iam_role.dlm](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role_policy.kms](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy_attachment.dlm](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy_attachment) | resource |
| [aws_iam_policy_document.assume](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.kms](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_partition.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/partition) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| name | Name of the cluster. The policy snapshots the volumes tagged `ratchet:cluster = <name>` and `ratchet:volume = data`, which ec2\_node puts on each data volume. | `string` | n/a | yes |
| cross\_region\_copy | Copy each snapshot to another region, kept retain\_days. kms\_key\_arn is a key in that region to encrypt the copies with; null uses that region's default EBS key. null: no copy. | ```object({ region = string retain_days = optional(number, 14) kms_key_arn = optional(string) })``` | `null` | no |
| kms\_key\_arns | Customer managed KMS keys that the snapshots use: the data volumes' key (data\_volume.kms\_key\_arn), if not the default EBS key, and cross\_region\_copy.kms\_key\_arn. The policy's role gets the rights DLM needs on them; each key's policy must let the account's IAM policies grant them. | `list(string)` | `[]` | no |
| retain\_count | Snapshots to keep of each volume: the oldest goes when a new one is made. 1 to 1000. | `number` | `14` | no |
| schedule | When to snapshot: every interval\_hours (1, 2, 3, 4, 6, 8, 12 or 24), starting at start\_time (HH:MM, UTC); or cron\_expression, such as "cron(0 3 ? * SUN *)", instead of both. DLM starts a snapshot within an hour of the time. | ```object({ interval_hours = optional(number, 24) start_time = optional(string, "03:00") cron_expression = optional(string) })``` | `{}` | no |
| tags | Tags for every resource. | `map(string)` | `{}` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| kms\_key\_arns | Customer managed keys that the role may use for the snapshots and their copies. |
| policy\_arn | ARN of the Data Lifecycle Manager policy. |
| policy\_id | ID of the Data Lifecycle Manager policy. |
| role\_arn | IAM role that DLM takes to make and delete the snapshots. |
| target\_tags | The tags that select the data volumes; each snapshot copies them and adds `ratchet:snapshot = scheduled`. |
<!-- END_TF_DOCS -->
