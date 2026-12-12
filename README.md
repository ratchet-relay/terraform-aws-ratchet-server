# terraform-aws-ratchet-server

Terraform module for [Ratchet Relay Server](https://github.com/ratchet-relay/ratchet-server) on
AWS, on EC2 or on EKS.

> [!WARNING]
> Work in progress, like the server itself: the `pki` and `dns` modules are written; the rest of
> the layout below is still a stub.

## Layout

| Path | What it is | State |
|------|------------|-------|
| `modules/pki` | CAs, node and client certificates, node KEKs, all in Secrets Manager; no key in the state | written |
| `modules/dns` | Route53 private zone and the node names | written |
| `modules/security_groups` | Port 7443 between nodes and from clients | stub |
| `modules/ec2_node` | One node: instance, its own EBS data volume, IAM role, the server image under systemd | stub |
| `modules/eks` | The AWS side of an EKS install (IRSA roles, storage class), and the Helm chart | stub |
| root module | An EC2 cluster: `pki`, `dns`, `security_groups` and one `ec2_node` for each node | stub |
| `examples/ec2-standalone`, `ec2-three-node`, `eks-three-node` | | stubs |

## Design rules

- **A node's identity is its `host:port`.** The node id is a hash of the address in the node's
  certificate. Peers dial that address and clients are redirected to it, so every node has a fixed
  name from `modules/dns`, and its data lives on storage that outlives the instance or pod.
- **EC2 and EKS share one contract:** the node names, the secret layout of `modules/pki`, and the
  server image `ghcr.io/ratchet-relay/ratchet-server` (UID 10001, `/etc/ratchet`,
  `/var/lib/ratchet`).
- **Founding the cluster is not done by Terraform.** `rr_cluster start-cluster` runs once, after
  every node is up and forming.
