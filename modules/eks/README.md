# eks

The AWS side of a Ratchet Relay cluster on an existing EKS cluster, for the Helm chart
[ratchet-relay/helm-chart-ratchet-server](https://github.com/ratchet-relay/helm-chart-ratchet-server).
It uses only the `aws` provider: it makes IAM roles and the Pod Identity associations, and
outputs what goes into Kubernetes, the chart's values and the SecretProviderClass manifests, for
you to apply with Helm and kubectl or your own deploy tool.

| What | How |
|------|-----|
| Secret access | An IAM role for the chart's ServiceAccount. Under EKS Pod Identity (default), each pod reads only its own node's certificate, key and KEK |
| Certificates in the pods | SecretProviderClass manifests for the Secrets Store CSI driver, and the chart's `tlsVolume`, `kekVolume` and `caVolume` set to them (`secrets_store_csi`) |
| Storage | A gp3 storage class on the EBS CSI driver, encrypted with `data_volume.kms_key_arn`, tagged `ratchet:cluster` and `ratchet:volume = data` so the backup module snapshots the volumes |
| Names | A Service per node behind an internal NLB, annotated with its node's host for external-dns, and an external-dns role limited to the dns module's zone |
| Chart values | `chart_values`: everything above, plus the nodes, `fullnameOverride`, `kek.encoding`, the image tag and the admin and probe Secrets' names |

## Usage

```hcl
module "eks" {
  source = "./modules/eks"

  name         = "orders"
  cluster_name = "prod"
  nodes = {
    for i, n in ["ratchet-0", "ratchet-1", "ratchet-2"] :
    n => { host = module.dns.fqdns[n], zone = ["us-east-1a", "us-east-1b", "us-east-1c"][i] }
  }
  pki = module.pki

  admin_principal   = "spiffe://example.org/ops/admin"
  admin_secret_name = "ratchet-admin"
  server_version    = "0.1.0-rc.1"
  external_dns      = { zone_arn = module.dns.zone_arn }
}
```

```sh
terraform output -raw secret_provider_classes | kubectl apply -f -
terraform output -json chart_values > eks-values.json   # JSON is YAML
helm install ratchet charts/ratchet-server -n ratchet -f eks-values.json -f my-values.yaml
```

`examples/eks-three-node` puts the dns, pki, backup and eks modules together.

## What the cluster needs

The module doesn't install anything in Kubernetes. The EKS cluster needs:

- the **eks-pod-identity-agent** add-on, with `identity = "pod_identity"`; or an IAM OIDC
  provider, with `identity = "irsa"`;
- the **aws-ebs-csi-driver** add-on. With a customer managed key in `data_volume.kms_key_arn`,
  give `ebs_csi_driver_role_name`, or the driver can't make the volumes;
- the **Secrets Store CSI driver** and its **AWS provider** (ASCP), with `secrets_store_csi`;
- the **AWS Load Balancer Controller**, with `load_balancers`;
- **external-dns**, with `--provider=aws --aws-zone-type=private` and the zone's domain filter,
  in the namespace and ServiceAccount of `external_dns`.

## How each pod reads only its own key

The chart runs one StatefulSet per node, all with one ServiceAccount, so a role per node can't be
told apart by ServiceAccount. EKS Pod Identity tags each role session with the pod's name, and
the chart names each node's pod `<fullname>-<node>-0`. So the role's policy gives each node's
secrets, `ratchet/<name>/node/<node>/*` (certificate, key and KEK), only to a session whose
`aws:PrincipalTag/kubernetes-pod-name` is that pod. The CA certificates, and the clients that
`pki` lets every node read for the probe, are open to every pod of the ServiceAccount, the
founding Job included. The secrets come from the pki module's outputs, its `node_policy_json`
among them, so a pod gets the rights an EC2 node has, split by pod.

The role's trust policy takes only sessions tagged with this cluster, the namespace and the
ServiceAccount. `chart_values` sets `fullnameOverride` to `fullname`: install the chart with it,
or the pods' names won't match and they read nothing.

A Kubernetes user who can make a pod named `<fullname>-<node>-0` in the namespace with that
ServiceAccount can read that node's key. Only the namespace's own controllers and admins should
be able to.

**IRSA** can't do this: its token names the ServiceAccount, never the pod. With
`identity = "irsa"`, every pod can read every node's key and KEK. Use it only where Pod Identity
isn't available.

## The KEK through the CSI driver

The pki module stores each node's KEK as base64 text, which the EC2 node decodes. The CSI
driver's AWS provider writes a secret as it is stored, with no option to decode it. So with
`secrets_store_csi`, `chart_values` sets the chart's `kek.encoding` to `base64`, and the pod
decodes the KEK at start. That value is in the chart since
[helm-chart-ratchet-server PR 2](https://github.com/ratchet-relay/helm-chart-ratchet-server/pull/2):
an older chart ignores it, and refuses the 44 bytes of text.

## Storage and snapshots

The storage class keeps volumes when their claim is deleted (the chart's `Retain`), and binds a
volume in the zone its pod is scheduled to. Give each node a `zone`: the chart pins the pod
there, so it never leaves its volume behind.

The volumes carry `ratchet:cluster = <name>` and `ratchet:volume = data`, the tags the backup
module's policy selects, so one backup module covers EC2 and EKS volumes of a cluster name. The
backup module's restore is for an EC2 node. On EKS, restore a standalone node by making a volume
from the snapshot, then a PersistentVolume and claim named as the StatefulSet expects
(`data-<fullname>-<node>-0`), before the pod starts. A clustered node can't be restored from a
snapshot (see the backup module).

## Names

Roles `ratchet-<name>-pods` and `ratchet-<name>-external-dns`, the storage class
`ratchet-<name>`, and the inline policy `ratchet-<name>-data-volume-key` on the EBS CSI driver's
role.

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
| [aws_eks_pod_identity_association.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/eks_pod_identity_association) | resource |
| [aws_iam_role.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role_policy.ebs_kms](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.external_dns](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.node](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_policy_document.ebs_kms](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.external_dns](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.node](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.trust](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_region.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/region) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| cluster\_name | Name of the existing EKS cluster that runs the chart. The Pod Identity associations are made in it, and the roles' trust policies accept no other cluster. | `string` | n/a | yes |
| name | Name of the Ratchet Relay cluster, as in the pki and backup modules. Tags the data volumes `ratchet:cluster = <name>` and names the IAM roles. | `string` | n/a | yes |
| nodes | The nodes, by name, as in the pki module: { host, zone, role }. host is the address in the node's certificate, usually the dns module's FQDN. zone is the availability zone the node's pod and volume stay in (rr.conf zone): give each node one, since an EBS volume cannot leave its zone. role is standalone, clustered (default) or read\_replica. | ```map(object({ host = string zone = optional(string) role = optional(string, "clustered") }))``` | n/a | yes |
| pki | The pki module's outputs: pass the module itself, `pki = module.pki`. The pods read their certificates, keys and KEKs from its secrets, under the rights of its node\_policy\_json. | ```object({ secret_name_prefix = string kms_key_arn = string ca_cert_secret_arns = object({ nodes = string, clients = string }) node_secret_arns = map(object({ cert = string, key = string, kek = string })) node_policy_json = map(string) })``` | n/a | yes |
| admin\_principal | SPIFFE ID of the admin client (the chart's adminPrincipal), which the founding Job uses. Usually the pki module's admin client ID. null: set it in your own values. | `string` | `null` | no |
| admin\_secret\_name | Kubernetes Secret with the admin client's certificate and key (tls.crt, tls.key), for the founding Job (found.adminSecret.secretName). The chart reads it as a Secret only. null: set it in your own values. | `string` | `null` | no |
| data\_volume | Each node's gp3 data volume: { size\_gib, iops, throughput, kms\_key\_arn }. kms\_key\_arn null uses the account's default EBS key. Volumes are tagged ratchet:cluster = <name> and ratchet:volume = data, so the backup module snapshots them as it does on EC2. | ```object({ size_gib = optional(number, 100) iops = optional(number, 3000) throughput = optional(number, 125) kms_key_arn = optional(string) })``` | `{}` | no |
| ebs\_csi\_driver\_role\_name | Name of the EBS CSI driver's IAM role. With data\_volume.kms\_key\_arn, the module gives it the rights on that key that the driver needs to make and attach encrypted volumes; the key's policy must let the account's IAM policies grant them. null: grant them yourself. | `string` | `null` | no |
| external\_dns | A role for external-dns, limited to the dns module's zone: { zone\_arn, namespace, service\_account }, where external-dns runs. It uses the same kind of identity as the pods, pod\_identity or irsa. null: none. | ```object({ zone_arn = string namespace = optional(string, "external-dns") service_account = optional(string, "external-dns") })``` | `null` | no |
| fullname | The chart's fullnameOverride, which chart\_values sets. It names the StatefulSets, so each node's pod is `<fullname>-<node>-0`, and the ServiceAccount, `<fullname>`. The secret policy matches pods by these names: install the chart with the values from chart\_values, or the pods read nothing. | `string` | `"ratchet"` | no |
| health\_secret\_name | Kubernetes Secret with a monitor client's certificate and key (tls.crt, tls.key), for the rr\_health readiness probe (health.secretName). null: the probe only checks that the listener takes connections. | `string` | `null` | no |
| identity | How the pods get AWS credentials to read their secrets. pod\_identity (default): EKS Pod Identity, and each pod reads only its own node's certificate, key and KEK, matched by the session tag kubernetes-pod-name. The cluster needs the eks-pod-identity-agent add-on. irsa: an IAM role for the service account; the token names the ServiceAccount, not the pod, so every pod can read every node's key and KEK. none: no role; the certificates come from elsewhere, such as cert-manager. | `string` | `"pod_identity"` | no |
| load\_balancers | A Service per node of type LoadBalancer, through the AWS Load Balancer Controller: an NLB with IP targets, internal unless internal = false, open to source\_ranges (empty: anywhere the NLB is reachable). Each Service carries the external-dns hostname annotation for its node's host. null: no Services per node; then the hosts must resolve to the pods another way. | ```object({ internal = optional(bool, true) source_ranges = optional(list(string), []) })``` | `{}` | no |
| namespace | Kubernetes namespace of the chart's release. | `string` | `"ratchet"` | no |
| oidc\_provider\_arn | ARN of the cluster's IAM OIDC provider, for identity = irsa. | `string` | `null` | no |
| secrets\_store\_csi | Mount each node's certificate, key and KEK, and the CA certificates, from Secrets Manager through the Secrets Store CSI driver and its AWS provider, which the cluster needs. The module outputs the SecretProviderClass manifests and sets the chart's volumes. false: chart\_values leaves the certificates to the chart's defaults, Secrets you make or cert-manager writes. | `bool` | `true` | no |
| server\_version | Server image tag without the v, such as 0.1.0-rc.1, for the chart's image.tag. null: the chart's appVersion. | `string` | `null` | no |
| storage\_class\_name | Name of the storage class the chart makes for the data volumes. Storage classes are cluster-wide. null: ratchet-<name>. | `string` | `null` | no |
| tags | Tags for every AWS resource. The data volumes get the storage class's tags only. | `map(string)` | `{}` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| chart\_values | Values for the ratchet-server chart: what this module knows (names, nodes, storage, volumes, identity, load balancers). Write them with yamlencode and give your own values after them with another -f. Install the chart into namespace. |
| external\_dns\_role\_arn | IAM role of external-dns, or null without external\_dns. Under IRSA, annotate external-dns's ServiceAccount with it (eks.amazonaws.com/role-arn); under Pod Identity, the association is made here. |
| node\_role\_arn | IAM role of the server pods, or null with identity = none. |
| pod\_names | Each node's pod, `<fullname>-<node>-0`, by node name: the names the secret policy matches under Pod Identity. |
| secret\_provider\_classes | With secrets\_store\_csi, the SecretProviderClass manifests the chart's volumes name, as YAML documents: one for each node's TLS files, one for its KEK, and one for the CA certificates. Apply them before the chart, for example with kubectl apply -f. Empty otherwise. |
| service\_account | { namespace, name } of the chart's ServiceAccount, which the pods' role trusts. |
| storage\_class | The data volumes' storage class: { name, provisioner, parameters }. gp3 on the EBS CSI driver, encrypted with data\_volume.kms\_key\_arn (or the default EBS key), and tagged ratchet:cluster = <name> and ratchet:volume = data, so the backup module snapshots the volumes. chart\_values has the chart make it. |
<!-- END_TF_DOCS -->
