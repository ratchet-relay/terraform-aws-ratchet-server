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
| terraform | n/a |

## Resources

| Name | Type |
| ---- | ---- |
| [aws_route53_record.node](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route53_record) | resource |
| [aws_route53_zone.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route53_zone) | resource |
| [terraform_data.zone_name_check](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [aws_route53_zone.given](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/route53_zone) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| node\_names | Names of the nodes. Each gets the name `<node name>.<zone_name>`, which is part of its identity: never rename a node that keeps its data. | `list(string)` | n/a | yes |
| zone\_name | Name of the private hosted zone that holds the node names, for example mq.internal. Each node is `<node name>.<zone_name>`. | `string` | n/a | yes |
| create\_zone | Make the private hosted zone. false uses the existing zone in zone\_id. | `bool` | `true` | no |
| records | A records to make: node name to its IP addresses. Leave a node out when something else owns its record, for example external-dns on EKS. | `map(list(string))` | `{}` | no |
| tags | Tags for the zone. | `map(string)` | `{}` | no |
| ttl | TTL of the node records, in seconds. Short, so that a replaced instance is found again soon. | `number` | `30` | no |
| vpc\_ids | VPCs to associate with a zone that this module makes. At least one when create\_zone is true. Clients in other VPCs need their VPC here, or an association of their own. | `list(string)` | `[]` | no |
| zone\_id | ID of an existing private hosted zone named zone\_name, when create\_zone is false. | `string` | `null` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| fqdns | Name of each node, `<node name>.<zone_name>`, by node name. Known at plan time: pass it to the pki module's nodes. |
| zone\_arn | ARN of the private hosted zone, for the IAM policy of external-dns. |
| zone\_id | ID of the private hosted zone. |
| zone\_name | Name of the private hosted zone. |
<!-- END_TF_DOCS -->
