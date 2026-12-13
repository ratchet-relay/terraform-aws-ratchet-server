# ec2_node

One Ratchet Relay node on EC2: an instance that runs the server image under systemd, with its
address and its data kept outside the instance.

| Part | Outlives the instance | Why |
|------|-----------------------|-----|
| Network interface | yes | The node's IP, for its DNS record. `private_ip` fixes it. |
| EBS data volume, `/var/lib/ratchet` | yes | The node's data, encrypted with the node's KEK. |
| IAM role and instance profile | yes | `pki`'s `node_policy_json` for this node, plus Session Manager. |
| Instance | no | Replaced when the bootstrap or the image changes. |

## What the instance does on first boot

The bootstrap, in the instance's user data, holds secret ARNs and never a secret.

1. Installs Docker on Amazon Linux 2023. The AMI follows the instance type: arm64 for Graviton,
   x86_64 otherwise.
2. Waits for the data volume. It formats the volume only when it holds no file system, and
   mounts it at `/var/lib/ratchet`, owned by UID 10001 with mode 0700.
3. Writes `ratchet-fetch`, which copies the certificates, the keys and the KEK from Secrets
   Manager into `/etc/ratchet`, then runs it.
4. Writes `rr.conf`, then starts `ratchet.service`. The service runs the image with host
   networking and its default arguments, and the server logs JSON to the journal
   (`journalctl -u ratchet`).

`ratchet-fetch` also runs before every start of the service. After `pki` renews certificates,
`systemctl restart ratchet` puts the new ones in place. It replaces files only when every secret
was read, so a new certificate never meets an old key. It replaces only the files whose content
changed, and prints the path of each one, so a run that prints nothing changed nothing. If Secrets
Manager can't be reached, the server starts with the files it has. The KEK is fetched only when it
is missing: it never changes under the node's data.

With `monitor_secret_arns`, the node also gets the monitor client's cert and key and a
`ratchet-health` command. It runs `rr_health` in the container, and its exit code is 0 healthy,
6 degraded, 7 unhealthy, 3 when the node doesn't answer, 1 when the node refuses the monitor
client, or 2 on a usage error. The monitor client needs an ACL rule with monitor on `"*"`.

With `monitoring`, from [modules/monitoring](../monitoring/README.md), the node does its part:

- **The log.** Docker's `awslogs` driver writes the server log to the node's own stream in the
  cluster's log group. The stream is made by the monitoring module, and the driver runs with
  `awslogs-create-stream=false`, so the node needs `logs:PutLogEvents` on that stream alone. It runs
  in non-blocking mode: while CloudWatch Logs can't be reached, the server keeps running, and lines
  past the 4 MB buffer are dropped. `journalctl -u ratchet` still shows the whole log, from the
  `docker run` that the service attaches to.
- **The certificate metric.** A timer runs `ratchet-cert-metric` every 15 minutes. It reads the
  certificate that the server presents on its listener, which is what clients see, not the file:
  a renewed file is served only after a restart. It publishes the days left on that certificate,
  or on the node CA or client CA if one ends sooner, as `CertificateDaysLeft` in the `Ratchet`
  namespace, with the dimensions `Cluster` and `Node`. While the server presents no certificate it
  publishes nothing, and the alarm counts the silence.

The role then also carries the monitoring module's policy for the node.

## Backups and restore

The data volume carries `ratchet:volume = data`, which the backup module's snapshot policy selects
by. The root volume never carries it. `restore_snapshot_id` makes the data volume from a
snapshot. That replaces the volume and the instance, and deletes the old volume after its final
snapshot, so it needs `final_snapshot` on. It is refused for a clustered node: see
[modules/backup](../backup/README.md#what-a-snapshot-is-good-for).

The instance's `volume_tags` tag the root volume at launch only. Afterwards the provider would
read them from the data volume too, and an update would strip its tags. So a change to `tags`
reaches the root volume when the instance is next replaced.

## rr.conf

The module writes the role, the zone (the subnet's availability zone), the listener, the TLS and
KEK paths, the admin principal, the extension path and the logging settings. `settings` adds the
rest by section, and the module refuses a setting it writes itself:

```hcl
settings = {
  storage        = { txlog_file_bytes = "512MB", fsync_policy = "group" }
  topic_defaults = { partitions = "4" }
}
```

The server checks the values when it starts; `rrd --config rr.conf --check` checks a file ahead of
time. The `rr_conf` output shows the file.

## Changes that replace the instance

A new `image`, `monitoring` turned on or off, a `restore_snapshot_id`, or any change to the
bootstrap or `rr.conf`, replaces the instance. Terraform
stops the old instance before it detaches the data volume. The new instance takes the same network
interface and volume, and the node rejoins with the same identity and data. Replace one node at a
time, and wait until the cluster lists it as healthy before you replace the next. A new AMI does
not replace a running node: the next replacement picks it up.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.11 |
| aws | >= 6.10 |

## Providers

| Name | Version |
| ---- | ------- |
| aws | >= 6.10 |

## Resources

| Name | Type |
| ---- | ---- |
| [aws_ebs_volume.data](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ebs_volume) | resource |
| [aws_iam_instance_profile.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_instance_profile) | resource |
| [aws_iam_role.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role_policy.monitoring](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.secrets](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy_attachment.ssm](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy_attachment) | resource |
| [aws_instance.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/instance) | resource |
| [aws_network_interface.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/network_interface) | resource |
| [aws_volume_attachment.data](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/volume_attachment) | resource |
| [aws_ec2_instance_type.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/ec2_instance_type) | data source |
| [aws_iam_policy_document.assume](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_partition.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/partition) | data source |
| [aws_region.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/region) | data source |
| [aws_ssm_parameter.ami](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/ssm_parameter) | data source |
| [aws_subnet.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/subnet) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| host | The name that peers and clients dial: the node's FQDN from the dns module, as in its certificate. | `string` | n/a | yes |
| image | Server image with a fixed version or digest, for example ghcr.io/ratchet-relay/ratchet-server:v0.1.0. A change replaces the instance. | `string` | n/a | yes |
| name | Name of the cluster. | `string` | n/a | yes |
| node\_name | Name of this node, as in the pki and dns modules. | `string` | n/a | yes |
| node\_policy\_json | IAM policy that lets the node read its secrets: the pki module's node\_policy\_json for this node. | `string` | n/a | yes |
| secret\_arns | The node's secrets from the pki module: its cert, key and kek (node\_secret\_arns), and the nodes and clients CA certificates (ca\_cert\_secret\_arns). | ```object({ cert = string key = string kek = string nodes_ca_cert = string clients_ca_cert = string })``` | n/a | yes |
| security\_group\_ids | Security groups of the node, such as the one from the security\_groups module. | `list(string)` | n/a | yes |
| subnet\_id | Subnet of the node. Its availability zone is the node's zone in rr.conf, and the data volume is made there. | `string` | n/a | yes |
| admin\_principal | SPIFFE ID that may create topics and set ACLs while no ACL rule exists (admin\_principal in rr.conf). Empty: nobody. | `string` | `""` | no |
| ami\_id | AMI to boot, or null for the latest Amazon Linux 2023 of the instance's architecture. A newer AMI does not replace a running node. | `string` | `null` | no |
| data\_volume | The EBS volume of the node's data (/var/lib/ratchet). It outlives the instance. Each data group reserves txlog\_file\_bytes (256MB by default) on every node, and the server syncs often, so size the IOPS and throughput for the write load. | ```object({ size_gib = optional(number, 100) type = optional(string, "gp3") iops = optional(number, 3000) throughput = optional(number, 125) kms_key_arn = optional(string) })``` | `{}` | no |
| enable\_ssm | Attach AmazonSSMManagedInstanceCore, for Session Manager instead of SSH and for running ratchet-health remotely. | `bool` | `true` | no |
| final\_snapshot | Take a snapshot of the data volume when it is destroyed. | `bool` | `true` | no |
| instance\_type | Instance type. Graviton (arm64) and x86\_64 both work: the image is built for both, and the AMI follows the type. | `string` | `"m7g.large"` | no |
| log\_level | Server log level: trace, debug, info, warn or error. The log is JSON on the journal: journalctl -u ratchet. | `string` | `"info"` | no |
| monitor\_secret\_arns | Cert and key of the monitor client (pki client\_secret\_arns), for the ratchet-health command on the node. null leaves it out. | ```object({ cert = string key = string })``` | `null` | no |
| monitoring | The node's part of the monitoring module, or null for none. log\_group and log\_stream: Docker's awslogs driver writes the server log there, and `journalctl -u ratchet` keeps showing it. metric\_namespace: a timer publishes CertificateDaysLeft there every 15 minutes, the days left on the certificate the server presents, or on the node CA or client CA if one ends sooner. policy\_json: the monitoring module's node\_policy\_json for this node. Turning it on or off, or a new log group, stream or namespace, replaces the instance; a new policy does not. | ```object({ log_group = string log_stream = string metric_namespace = string policy_json = string })``` | `null` | no |
| port | Port of the node listener (listen\_port), as in its certificate. | `number` | `7443` | no |
| private\_ip | Fixed private IP of the node, or null to take one from the subnet. Either way it stays across instance replacements. | `string` | `null` | no |
| restore\_snapshot\_id | Snapshot of a data volume to restore, such as one from the backup module. Setting it replaces the data volume with one made from the snapshot, and the instance with it. The old volume is deleted after its final snapshot, so final\_snapshot must be on. Once applied, it can be dropped: that changes nothing. Restore a standalone node only: a clustered node restored from an older copy can lose committed entries (see the backup module). | `string` | `null` | no |
| role | standalone (one node, no cluster), clustered, or read\_replica (serves consumers, never votes). A read replica runs with server\_role = clustered, as the server takes no read\_replica role yet: found\_cluster joins it with add-node --read-only. | `string` | `"clustered"` | no |
| root\_volume\_size\_gib | Size of the root volume. The server's data is on the data volume, not here. | `number` | `20` | no |
| settings | More rr.conf settings, by section, for example { storage = { txlog\_file\_bytes = "512MB" } }. The settings that this module writes (listener, TLS files, KEK, role, zone, admin principal, extension path, log format and file) cannot be set here: use the module's variables. | `map(map(string))` | `{}` | no |
| tags | Tags for every resource. | `map(string)` | `{}` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| availability\_zone | Availability zone of the node: its zone in rr.conf. |
| bootstrap | The bootstrap script in the instance's user data. It holds secret ARNs, never secrets. |
| data\_volume\_id | EBS volume of the node's data. |
| instance\_id | ID of the instance. It changes when the instance is replaced. |
| network\_interface\_id | Network interface of the node. |
| private\_ip | Private IP of the node, for its DNS record. It stays across instance replacements. |
| role\_name | IAM role of the node. |
| rr\_conf | The rr.conf that the node runs with. |
<!-- END_TF_DOCS -->
