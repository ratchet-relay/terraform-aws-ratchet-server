# terraform-aws-ratchet-server

[![Checks](https://github.com/ratchet-relay/terraform-aws-ratchet-server/actions/workflows/checks.yml/badge.svg?branch=main)](https://github.com/ratchet-relay/terraform-aws-ratchet-server/actions/workflows/checks.yml?query=branch%3Amain)
[![Integration](https://github.com/ratchet-relay/terraform-aws-ratchet-server/actions/workflows/integration.yml/badge.svg?event=merge_group)](https://github.com/ratchet-relay/terraform-aws-ratchet-server/actions/workflows/integration.yml?query=event%3Amerge_group)

Terraform module for [Ratchet Relay Server](https://github.com/ratchet-relay/ratchet-server) on
AWS, on EC2 or on EKS.

> [!WARNING]
> Work in progress, like the server itself. The EC2 path is written but has not yet booted in a
> real AWS account: that waits for the first published server image. The EKS path has the same
> limit, and needs the Helm chart's `kek.encoding` ([chart PR 2](https://github.com/ratchet-relay/helm-chart-ratchet-server/pull/2)).

## Layout

| Path | What it is | State |
|------|------------|-------|
| `modules/pki` | CAs, node and client certificates, node KEKs, all in Secrets Manager; no key in the state | written |
| `modules/dns` | Route53 private zone and the node names | written |
| `modules/security_groups` | Port 7443 between nodes and from clients | written |
| `modules/ec2_node` | One node: instance, its own network interface and EBS data volume, IAM role, the server image under systemd | written |
| `modules/monitoring` | The server log in CloudWatch Logs, alarms on each node's status checks and certificates, an SNS topic | written |
| `modules/backup` | Scheduled snapshots of every node's data volume (Data Lifecycle Manager) | written |
| `modules/eks` | The AWS side of an EKS install: per-pod secret access through EKS Pod Identity (or IRSA), the gp3 storage class, external-dns's role, and the values for the [Helm chart](https://github.com/ratchet-relay/helm-chart-ratchet-server) | written |
| root module | An EC2 cluster: `pki`, `dns`, `security_groups`, one `ec2_node` for each node, and optionally `monitoring` and `backup` | written |
| `examples/ec2-standalone`, `examples/ec2-three-node` | The root module, one node or three | written |
| `examples/eks-three-node` | `dns`, `pki`, `backup` and `eks` for three nodes on an existing EKS cluster | written |

## An EC2 cluster

```hcl
module "ratchet_server" {
  source = "github.com/ratchet-relay/terraform-aws-ratchet-server"

  name         = "orders"
  vpc_id       = module.vpc.vpc_id
  zone_name    = "ratchet.internal"
  trust_domain = "example.org"
  server_version = "0.1.0"

  nodes = {
    ratchet-0 = { subnet_id = module.vpc.private_subnets[0] }
    ratchet-1 = { subnet_id = module.vpc.private_subnets[1] }
    ratchet-2 = { subnet_id = module.vpc.private_subnets[2] }
  }

  clients = {
    admin   = "spiffe://example.org/ops/admin"
    monitor = "spiffe://example.org/ops/monitor"
  }
  admin_client   = "admin"
  monitor_client = "monitor"

  node_ca            = { cert_pem = file("nodes-ca.pem"), key_secret_arn = var.nodes_ca_key_arn }
  client_ca          = { cert_pem = file("clients-ca.pem"), key_secret_arn = var.clients_ca_key_arn }
  client_cidr_blocks = [module.vpc.vpc_cidr_block]
}
```

Each node runs `ghcr.io/ratchet-relay/ratchet-server:v<server_version>`. `server_version` has no
default: a new version replaces every instance, so an upgrade is always a line you change, never a
side effect of a new release of this module. Point `image_repository` at a mirror, such as an ECR
pull-through cache for nodes without a way to ghcr.io; it must carry the release tags.

For a single node, give one node with `role = "standalone"`. A cluster has 3 to 16 clustered
nodes, plus any read replicas (`role = "read_replica"`). Each node's subnet sets its zone in
`rr.conf`, so spread the clustered nodes over availability zones. A read replica runs with
`server_role = clustered`, since the server takes no `read_replica` role yet: `found_cluster`
joins it with `add-node --read-only`, so it never votes.

**Founding.** After the first apply, every node starts and waits to be founded. The `found_cluster`
output gives the commands. Run them with the admin client's cert and key, from a host that can
reach the nodes:

```sh
rr_cluster start-cluster --node=ratchet-0.ratchet.internal:7443 --node=... \
  --cert=admin.pem --key=admin.key --ca=nodes-ca.pem
```

The admin client is `admin_principal`. It may create topics and set ACLs only while the cluster has
no ACL rule, so give it a rule of its own before you add others.

**Upgrades.** A new `server_version` replaces every instance in one apply. Each node keeps its
address and data, but the whole cluster restarts at once. To roll an upgrade instead, give one
node the new version (`ratchet-0 = { subnet_id = ..., server_version = "0.2.0" }`), apply, and
wait for `rr_cluster list-nodes` to show the node healthy. Repeat for each node, then set
`server_version` and drop the per-node versions: that last apply changes nothing.

**Certificate renewal.** Node and client certificates last a year, and a CA that the module makes
lasts ten. Only an apply makes new certificates: the first apply within 30 days of a certificate's
end date renews it, with the same key and without replacing an instance. So run an apply at least
that often, for example from a weekly scheduled pipeline. A running node keeps its old certificate
until its server restarts, because at `v0.1.0-rc.1` `rrd` reloads TLS files only when their
paths change (ratchet-server issue 118). After an apply that renews certificates, and before the
old ones end, restart one node at a time through Session Manager with
`sudo systemctl restart ratchet`. The service fetches the new files before it starts. Wait for
`rr_cluster list-nodes` to show the node healthy before the next one.

`node_certificate_expiry` gives the earliest end date that each node depends on: its certificate,
the node CA or the client CA. `certificate_expiry` gives every certificate's end date. With
`monitoring` on, each node's alarm watches the certificate it actually presents (see below). This
module never renews a CA.

**CA keys off AWS.** With `node_ca` and `client_ca` set to `{ cert_pem, offline = true }`, the CA
keys never reach AWS. An apply makes each new node's and client's key and a CSR; you sign the
CSRs from `certificate_requests` where the CA keys live, and apply again with the certificates in
`signed_certificates`. Renewal works the same way: `certificates_to_sign` lists what is new or
due. A new node cannot start before its certificate is applied. See
[modules/pki](modules/pki/README.md#offline--cert_pem-offline--true--for-production).

**Monitoring.** `monitoring = {}` turns on [modules/monitoring](modules/monitoring/README.md):

- the server log in the log group `/ratchet/<name>`, one stream per node, through Docker's
  `awslogs` driver (`journalctl -u ratchet` keeps working);
- alarms on each node's EC2 status checks, system, instance and attached EBS;
- an alarm on each node's certificate: a timer on the node publishes the days left on the
  certificate its server presents, or on a CA if one ends sooner, and the alarm fires below
  `certificate_days_left` (30, the renewal window) or when the node stops reporting;
- an SNS topic that every alarm notifies, or yours in `alarm_topic_arn`. Subscribe to it.

```hcl
monitoring = {
  log_retention_days = 365
  alarm_topic_arn    = aws_sns_topic.oncall.arn
}
```

Turning monitoring on changes every node's bootstrap, so it replaces every instance in one apply,
as a new `server_version` does. To roll it instead, turn it on with every node held back
(`ratchet-0 = { subnet_id = ..., monitoring = false }`, and so on), apply, then drop
`monitoring = false` from one node at a time, waiting for `rr_cluster list-nodes` to show it
healthy before the next. A held-back node keeps its status check alarms.

**Backups.** `backup = {}` turns on [modules/backup](modules/backup/README.md): a snapshot of
every node's data volume each day at 03:00 UTC, 14 kept, by default. Set `schedule`,
`retain_count` and `cross_region_copy` to change that. A snapshot is crash-consistent, and is
encrypted like its volume.

What a snapshot can restore depends on the role:

- **A standalone node** can be restored from one: set `restore_snapshot_id` on the node and
  apply, with `final_snapshot` on. The current data volume is deleted after its final snapshot,
  and the instance is replaced. Clients then see the data go back to the snapshot, so read
  [the backup module](modules/backup/README.md#what-a-snapshot-is-good-for) first.
- **A clustered node** must not be restored from a snapshot, and the module refuses it. The
  server does not detect a node rolled back in time, which can lose committed entries
  ([ratchet-server issue 138](https://github.com/ratchet-relay/ratchet-server/issues/138)).
  Repair one from its peers: `rr_cluster drop-node`, wipe its data, start it, `add-node`.
- **A whole cluster** can't be restored from snapshots either, until that issue is fixed.

## Design rules

- **A node's identity is its `host:port`.** The node id is a hash of the address in the node's
  certificate. Peers dial that address and clients are redirected to it, so every node has a fixed
  name from `modules/dns`, and its data lives on storage that outlives the instance or pod.
- **EC2 and EKS share one contract:** the node names, the secret layout of `modules/pki`, and the
  server image `ghcr.io/ratchet-relay/ratchet-server:v<server_version>` (UID 10001,
  `/etc/ratchet`, `/var/lib/ratchet`).
- **The cluster name is a namespace shared with the UI module.** Everything here is named from
  `ratchet` and the cluster `name`: secrets under `ratchet/<name>/` (`ca/`, `node/`, `client/`),
  the KMS aliases `alias/ratchet-<name>` and `alias/ratchet-<name>-monitoring`, the security
  group `ratchet-<name>-node`, IAM roles and instance profiles `ratchet-node-*`, the EKS roles
  `ratchet-<name>-pods` and `ratchet-<name>-external-dns`, the storage class `ratchet-<name>`, the log group
  `/ratchet/<name>`, the topic `ratchet-<name>-alarms`, alarms `ratchet-<name>-<node>-*`, the
  backup role `ratchet-backup-*`, and the tags `ratchet:cluster`, `ratchet:node`, `ratchet:volume`
  and `ratchet:snapshot`. The
  ratchet-ui module uses the same cluster name with a `ui` segment in every name it makes
  (`ratchet/<name>/ui/`, `ratchet-<name>-ui`, `ratchet:ui`), so nothing in this module may take a
  name with that segment.
- **Hyphens in published names, underscores in Terraform code.** The repository and registry
  name is `ratchet-server` (`terraform-aws-ratchet-server`, `ratchet-relay/ratchet-server/aws`),
  as the registry's `terraform-<provider>-<name>` convention has it. A configuration labels the
  module block with underscores, as HashiCorp's style guide and tflint's naming rule expect:
  `module "ratchet_server"`, beside `module "ratchet_ui"`.
- **Founding the cluster is not done by Terraform.** `rr_cluster start-cluster` runs once, after
  every node is up and forming.

## Tests

| Layer | What | When |
|-------|------|------|
| Static | `terraform fmt` and `validate`, tflint (with the AWS rules), trivy, terraform-docs up to date | every push and pull request (`checks.yml`) |
| Unit | `terraform test`, offline, in `tests` and `modules/*/tests`: names, wiring, `rr.conf`, alarms, the backup policy, IAM statements, inputs that must be refused, no key through a stored attribute; shellcheck of the rendered node bootstrap, and its `ratchet-fetch` and `ratchet-cert-metric` run in an Amazon Linux 2023 container | every push and pull request (`checks.yml`) |
| Integration | [`tests/integration`](tests/integration/README.md): apply against moto, then check certificates, keys, KEKs, the state, a whole EC2 cluster, and a standalone node restored from a snapshot | merge queue, or by hand (`integration.yml`) |
| Versions | the integration tests again, at the lowest Terraform and provider versions the modules allow | merge queue, or by hand (`integration.yml`) |

Planned: a nightly run in a real AWS account that applies `examples/ec2-standalone`, checks the
node with `rr_health` and destroys it. It covers what moto cannot: IAM and KMS policies, and a
booted instance, including its log reaching CloudWatch and its certificate metric.

A module's README opts in to terraform-docs with the `BEGIN_TF_DOCS` and `END_TF_DOCS` markers.
To update it: `terraform-docs --config .terraform-docs.yml modules/<name>`.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.11 |
| aws | >= 6.10 |
| random | >= 3.9 |
| tls | >= 4.4 |

## Modules

| Name | Source | Version |
| ---- | ------ | ------- |
| backup | ./modules/backup | n/a |
| dns | ./modules/dns | n/a |
| monitoring | ./modules/monitoring | n/a |
| node | ./modules/ec2_node | n/a |
| pki | ./modules/pki | n/a |
| security\_groups | ./modules/security_groups | n/a |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| client\_ca | The CA of the client certificates, as node\_ca. | ```object({ generate = optional(bool, false) cert_pem = optional(string) key_secret_arn = optional(string) offline = optional(bool, false) })``` | n/a | yes |
| name | Name of the cluster. It prefixes the secrets (`ratchet/<name>`), the KMS alias and the security group. | `string` | n/a | yes |
| node\_ca | The CA of the node certificates: { generate = true }; { cert\_pem, key\_secret\_arn } of your own; or { cert\_pem, offline = true }, which keeps the CA key out of AWS and signs through signed\_certificates. See the pki module. | ```object({ generate = optional(bool, false) cert_pem = optional(string) key_secret_arn = optional(string) offline = optional(bool, false) })``` | n/a | yes |
| nodes | The nodes, by name. The name is the node's host in the zone: `<name>.<zone_name>`. One node with role standalone, or 3 to 16 clustered nodes plus any read replicas. Spread the clustered nodes over availability zones: each subnet's zone is the node's zone in rr.conf. private\_ip fixes the node's address; by default it takes one from the subnet, and keeps it across instance replacements either way. server\_version overrides the cluster's version for one node, to roll an upgrade one node at a time. monitoring = false keeps one node from shipping its log and publishing its certificate metric while monitoring is on, to turn it on one node at a time: each change replaces the node's instance. restore\_snapshot\_id restores a standalone node's data volume from a snapshot: see the README. | ```map(object({ subnet_id = string role = optional(string, "clustered") private_ip = optional(string) instance_type = optional(string) server_version = optional(string) monitoring = optional(bool, true) restore_snapshot_id = optional(string) }))``` | n/a | yes |
| server\_version | Version of Ratchet Relay Server to run, such as 0.1.0 or v0.1.0-rc.1: a release tag, with or without its v. Every node runs `<image_repository>:v<version>`. A change replaces every instance that names no version of its own: see the README before an upgrade. | `string` | n/a | yes |
| trust\_domain | SPIFFE trust domain of the cluster: node IDs are `spiffe://<trust_domain>/node/<host>:<port>`. | `string` | n/a | yes |
| vpc\_id | VPC of the nodes. The private hosted zone is associated with it. | `string` | n/a | yes |
| zone\_name | Private hosted zone of the node names, for example ratchet.internal. | `string` | n/a | yes |
| admin\_client | Name of a client in clients that may create topics and set ACLs while no ACL rule exists (admin\_principal), and that founds the cluster. null: none. | `string` | `null` | no |
| ami\_id | AMI of the nodes, or null for the latest Amazon Linux 2023 of each instance's architecture. | `string` | `null` | no |
| backup | Scheduled snapshots of every node's data volume, or null for none. { schedule, retain\_count, cross\_region\_copy }: see modules/backup. By default a snapshot a day at 03:00 UTC, 14 kept. Only a standalone node may be restored from one: see the README. | ```object({ schedule = optional(object({ interval_hours = optional(number, 24) start_time = optional(string, "03:00") cron_expression = optional(string) }), {}) retain_count = optional(number, 14) cross_region_copy = optional(object({ region = string retain_days = optional(number, 14) kms_key_arn = optional(string) })) })``` | `null` | no |
| ca\_key\_readers | IAM roles and users, besides the caller, that may read a generated CA key. | `list(string)` | `[]` | no |
| client\_cidr\_blocks | IPv4 CIDR blocks of the clients. Each client must reach every node. | `list(string)` | `[]` | no |
| client\_security\_group\_ids | Security groups of the clients. | `list(string)` | `[]` | no |
| clients | Client certificates to issue, by name: name => SPIFFE ID. The IDs need ACL rules on the cluster, except the admin client while no rule exists. | `map(string)` | `{}` | no |
| create\_kms\_key | Create the KMS key of the secrets. false uses kms\_key\_arn. | `bool` | `true` | no |
| create\_zone | Create the private hosted zone. false uses zone\_id. | `bool` | `true` | no |
| data\_volume | The EBS data volume of each node: { size\_gib, type, iops, throughput, kms\_key\_arn }. See the ec2\_node module. | ```object({ size_gib = optional(number, 100) type = optional(string, "gp3") iops = optional(number, 3000) throughput = optional(number, 125) kms_key_arn = optional(string) })``` | `{}` | no |
| egress\_cidr\_blocks | Where the nodes may connect: peers, ghcr.io and the AWS APIs. | `list(string)` | ```[ "0.0.0.0/0" ]``` | no |
| enable\_ssm | Let the nodes use Session Manager: no SSH, and ratchet-health runs through SSM. | `bool` | `true` | no |
| final\_snapshot | Take a snapshot of each data volume when it is destroyed. | `bool` | `true` | no |
| image\_repository | Where the nodes pull the server image from: the release repository, or a mirror of it such as an ECR pull-through cache. Its tags must be the release tags. | `string` | `"ghcr.io/ratchet-relay/ratchet-server"` | no |
| instance\_type | Instance type of every node that names none. arm64 and x86\_64 both work. | `string` | `"m7g.large"` | no |
| kms\_key\_arn | KMS key of the secrets, when create\_kms\_key is false. | `string` | `null` | no |
| log\_level | Server log level: trace, debug, info, warn or error. | `string` | `"info"` | no |
| monitor\_client | Name of a client in clients whose cert and key each node holds, for the ratchet-health command. It needs an ACL rule with monitor on "*". null: none. | `string` | `null` | no |
| monitoring | The monitoring module, or null for none: the server log in the log group `/ratchet/<name>`, alarms on each node's status checks and certificates, and an SNS topic. { log\_retention\_days, alarm\_topic\_arn, kms\_key\_arn, certificate\_days\_left }: see modules/monitoring. Turning it on replaces every instance in one apply, as a new server\_version does; to roll it, see the README. | ```object({ log_retention_days = optional(number, 90) alarm_topic_arn = optional(string) kms_key_arn = optional(string) certificate_days_left = optional(number, 30) })``` | `null` | no |
| port | Port of every node (listen\_port). Peers and clients both use it. | `number` | `7443` | no |
| recovery\_window\_in\_days | Recovery window of a deleted secret: 0, or 7 to 30. | `number` | `30` | no |
| settings | More rr.conf settings for every node, by section. See the ec2\_node module. | `map(map(string))` | `{}` | no |
| signed\_certificates | Under an offline CA: the certificates you signed from certificate\_requests, as PEM by path (node/<name>, client/<name>). See the pki module. | `map(string)` | `{}` | no |
| tags | Tags for every resource. | `map(string)` | `{}` | no |
| zone\_id | Existing private hosted zone named zone\_name, when create\_zone is false. | `string` | `null` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| backup | With backup on: { policy\_id, role\_arn, target\_tags }. null with backup off. |
| certificate\_expiry | End date of each certificate (RFC 3339), by its path under secret\_name\_prefix: ca/nodes, ca/clients, node/<name> and client/<name>. See the README on renewal. |
| certificate\_requests | Under an offline CA, by path (node/<name>, client/<name>): { csr\_pem, uri, ca, command }, to sign where the CA key lives. See the pki module. |
| certificates\_to\_sign | Paths under an offline CA to sign and give back in signed\_certificates: new or rekeyed, or due for renewal. A node in it cannot start until its certificate is applied. |
| client\_ca\_cert\_pem | Certificate of the client CA. |
| client\_secret\_arns | Secrets of each client's cert and key, by client name. |
| data\_volume\_ids | EBS data volume of each node, by node name. It outlives the instance. |
| endpoints | host:port of each node, by node name: what clients and peers dial. |
| found\_cluster | The commands that found the cluster once every node is up, run as the admin client: start-cluster, then add-node for each read replica. Empty for a standalone node. |
| images | Server image of each node, by node name. |
| instance\_ids | Instance of each node, by node name, for Session Manager. |
| monitoring | With monitoring on: { log\_group\_name, alarm\_topic\_arn, kms\_key\_arn, metric\_namespace, alarm\_names }, alarm\_names by node name. null with monitoring off. |
| node\_ca\_cert\_pem | Certificate of the node CA: the --ca of clients. |
| node\_certificate\_expiry | Earliest end date (RFC 3339) of what each node needs, by node name: its own certificate, the node CA and the client CA. Alarm on it. |
| node\_ids | SPIFFE ID of each node, by node name. |
| private\_ips | Private IP of each node, by node name. |
| rr\_conf | The rr.conf of each node, by node name. |
| secret\_name\_prefix | Prefix of every secret of the cluster. |
| security\_group\_id | Security group of the nodes. |
| server\_versions | Server version of each node, by node name, as its release tag. |
| zone\_id | Private hosted zone of the node names. |
<!-- END_TF_DOCS -->

## License

Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
