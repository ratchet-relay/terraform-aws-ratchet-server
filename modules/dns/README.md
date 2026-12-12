# dns

The names of the nodes: a Route53 private hosted zone and an A record for each node.

A Ratchet Relay node is identified by the `host:port` in its certificate. Peers dial that address,
and a node redirects clients to it, so the name must be stable and reachable by every peer and
client. This module fixes the names, `<node name>.<zone_name>`, before any instance exists. The
`fqdns` output is known at plan time, so the pki module can sign certificates for the names while
the records wait for the instances' addresses.

## Usage

```hcl
module "dns" {
  source     = "./modules/dns"
  zone_name  = "mq.internal"
  vpc_ids    = [module.vpc.vpc_id]
  node_names = ["ratchet-0", "ratchet-1", "ratchet-2"]
  records    = { for k, n in module.node : k => [n.private_ip] }
}
```

To use a zone you have, set `create_zone = false` and `zone_id`. The module checks that the zone
has the name in `zone_name`. Use a private zone: the names point at private addresses.

On EKS, leave `records` empty and let external-dns own the records. `zone_arn` is the resource for
its IAM policy.

Clients in another VPC need that VPC associated with the zone: add it to `vpc_ids`, or associate it
outside this module. Don't do both for the same VPC: the zone resource and a separate association
then fight over it.

## Inputs

| Name | Default | Description |
|------|---------|-------------|
| `zone_name` | | Zone name, such as `mq.internal`, without a trailing dot. |
| `create_zone` | `true` | Make the zone; `false` uses `zone_id`. |
| `zone_id` | `null` | Existing private zone, when `create_zone` is `false`. |
| `vpc_ids` | `[]` | VPCs of a zone made here. At least one. |
| `node_names` | | Node names: 1 to 63 lowercase letters, digits or `-`. |
| `records` | `{}` | Node name to IP addresses. Leave out nodes whose record another tool owns. |
| `ttl` | `30` | TTL of the records, in seconds. |
| `tags` | `{}` | Tags for the zone. |

## Outputs

`zone_id`, `zone_arn`, `zone_name`, `fqdns` (by node name).
