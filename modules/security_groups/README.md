# security_groups

The security group of the Ratchet Relay nodes. Node links and client connections both use the
listener port (7443 by default), with mutual TLS, so one rule set covers them:

- **Between nodes:** the port, from the group itself.
- **From clients:** the port, from `client_cidr_blocks` and `client_security_group_ids`. A node
  redirects a client to the leader of a group, so every client must reach every node, not only
  one. `0.0.0.0/0` is refused.
- **Out:** anywhere by default (`egress_cidr_blocks`), because a node pulls the server image from
  ghcr.io and calls Secrets Manager and SSM. Narrow it when the VPC has endpoints for those and a
  way to the image.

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
| [aws_security_group.node](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group) | resource |
| [aws_vpc_security_group_egress_rule.out](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_egress_rule) | resource |
| [aws_vpc_security_group_ingress_rule.client_cidr](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_ingress_rule) | resource |
| [aws_vpc_security_group_ingress_rule.client_group](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_ingress_rule) | resource |
| [aws_vpc_security_group_ingress_rule.peers](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_ingress_rule) | resource |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| name | Name of the cluster: the security group is ratchet-<name>-node. | `string` | n/a | yes |
| vpc\_id | VPC of the nodes. | `string` | n/a | yes |
| client\_cidr\_blocks | IPv4 CIDR blocks of the clients that may reach the nodes. A client that a node redirects must reach every node, not only one. | `list(string)` | `[]` | no |
| client\_security\_group\_ids | Security groups of the clients that may reach the nodes. | `list(string)` | `[]` | no |
| egress\_cidr\_blocks | Where the nodes may connect: other nodes, ghcr.io for the server image, and the AWS APIs (Secrets Manager, SSM). The default allows any address; narrow it when the VPC reaches those through endpoints and a proxy. | `list(string)` | ```[ "0.0.0.0/0" ]``` | no |
| port | Port of the node listener (listen\_port). Peers and clients both use it. | `number` | `7443` | no |
| tags | Tags for every resource. | `map(string)` | `{}` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| security\_group\_id | Security group of the nodes. |
<!-- END_TF_DOCS -->
