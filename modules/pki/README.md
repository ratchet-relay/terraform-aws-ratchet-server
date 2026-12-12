# pki

Certificates, private keys and KEKs for a Ratchet Relay cluster, kept in AWS Secrets Manager under
`ratchet/<name>/`. The EC2 nodes and the Helm chart (through External Secrets) read the same
secrets.

**No private key and no KEK is ever in the Terraform state.** Each key is made by an ephemeral
resource and written with a write-only argument (`secret_string_wo`). To sign, the module reads
the key back from Secrets Manager, ephemerally, so a certificate always matches the key in its
secret, even after an apply that stopped halfway. The state holds certificates, CSRs and secret
ARNs, which are public.

Needs Terraform 1.11, the aws provider 6.0, tls 4.4 and random 3.9, or newer. The identity that
runs Terraform needs `secretsmanager:PutSecretValue` and `GetSecretValue` on these secrets, and
`kms:Encrypt`/`Decrypt` on the key.

## What it makes

| Secret | Holds | Format |
|--------|-------|--------|
| `ratchet/<name>/ca/nodes/cert` | node CA (`peer_tls_ca`, and the `--ca` of clients) | PEM |
| `ratchet/<name>/ca/clients/cert` | client CA (`tls_ca`) | PEM |
| `ratchet/<name>/ca/{nodes,clients}/key` | CA private key, only for a CA made here | PEM |
| `ratchet/<name>/node/<node>/cert` | node certificate, URI SAN `spiffe://<trust_domain>/node/<host>:<port>` | PEM |
| `ratchet/<name>/node/<node>/key` | node private key (ECDSA P-256) | PEM |
| `ratchet/<name>/node/<node>/kek` | node KEK, 32 random bytes | base64 |
| `ratchet/<name>/client/<client>/cert` | client certificate, URI SAN = the client's SPIFFE ID | PEM |
| `ratchet/<name>/client/<client>/key` | client private key | PEM |

In the [server image](https://github.com/ratchet-relay/ratchet-server), these become
`/etc/ratchet/tls/server.pem`, `server.key`, `nodes-ca.pem`, `clients-ca.pem` and
`/etc/ratchet/keys/kek.bin`. The KEK must be base64-decoded to exactly 32 bytes, mode 0600,
owned by UID 10001.

Each node gets its own KEK: a node rewraps the keys it receives under its own KEK, so nodes do not
share one. A KEK is written once and never changed by this module. **A node cannot read its data
without the KEK it was written with:** losing the secret loses the node's data. That is why
`recovery_window_in_days` defaults to 30.

`node_policy_json` gives each node read access to its own cert, key and KEK, to both CA
certificates and to the clients in `node_readable_clients` (the monitor client for the health
probe), plus `kms:Decrypt` through Secrets Manager only. Attach it to the EC2 instance role or the
IRSA role.

## CAs: a choice you make

**Whoever can read the client CA key can make any client identity, the admin included, and the
server cannot revoke a certificate yet. Whoever can read the node CA key can join the cluster as
any node.** So `node_ca` and `client_ca` have no default: each one says where its CA comes from.

### Made here: `{ generate = true }`, for tests and trials

The module makes the CA. Its key is made ephemerally and kept only in Secrets Manager, never in
the state. The client CA has `pathlen:1`, for `rr_certgen intermediate`.

The secret of each CA key gets a resource policy that refuses `GetSecretValue`,
`PutSecretValue` and `UpdateSecret` to every principal except the identity that runs Terraform
and the ARNs in `ca_key_readers`, whatever their IAM policies allow. Add to `ca_key_readers`
any other role that runs plan or apply for this module, or its plans fail. The policy does not
stop an account admin from changing the policy itself, so nobody is locked out, but that change
is a deliberate act that CloudTrail records.

**Known gap:** the `tls` provider cannot write `pathlen:0` (it treats 0 as "no limit"), so a node
CA made here has no path length limit, unlike the CA that `cmake --install` makes. Only the holder
of the node CA key could use that to sign an intermediate.

### Brought: `{ cert_pem, key_secret_arn }`

Make the CA yourself and keep its key in a secret whose access you control. The module reads the
key only to sign, during plan and apply. Give that secret a resource policy like the one above:
the module does not manage a secret it did not make. A node CA made with `pathlen:0`:

```sh
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes \
  -keyout nodes-ca.key -out nodes-ca.pem -subj "/CN=rr node ca" -days 3650 \
  -addext "basicConstraints=critical,CA:TRUE,pathlen:0" \
  -addext "keyUsage=critical,keyCertSign,cRLSign"
aws secretsmanager create-secret --name my/nodes-ca-key --secret-string file://nodes-ca.key
```

```hcl
node_ca = {
  cert_pem       = file("nodes-ca.pem")
  key_secret_arn = "arn:aws:secretsmanager:...:secret:my/nodes-ca-key-AbCdEf"
}
```

The node CA and the client CA must be two different CAs: a node trusts only `peer_tls_ca` to vouch
for a node.

Either way, the CA key sits in AWS. A mode where the CA keys never reach AWS, with certificates
signed offline, is planned.

## Renewal and rotation

- A certificate is renewed with the same key on the first apply within `cert_early_renewal_hours`
  of its expiry, so run at least one apply in that window. A running node reads the new
  certificate when its server restarts: at `v0.1.0-rc.1`, `rr_ctl reload` (SIGHUP) reloads the
  TLS files only when their paths in `rr.conf` change (ratchet-server issue 118).
- `certificate_expiry` gives each certificate's end date, and `node_certificate_expiry` the
  earliest one that each node depends on, for an alarm. A CA is never renewed here.
- Raising `key_version` makes new keys and certificates for every node and client. CA keys and
  KEKs do not change.
- A node's certificate names its host and port. Changing a host in `nodes` makes a new
  certificate, but the node keeps the old identity in its data: never rename a node that keeps
  its data.

## Example

```hcl
module "dns" {
  source     = "./modules/dns"
  zone_name  = "mq.internal"
  vpc_ids    = [module.vpc.vpc_id]
  node_names = ["ratchet-0", "ratchet-1", "ratchet-2"]
}

module "pki" {
  source       = "./modules/pki"
  name         = "orders"
  trust_domain = "example.org"
  nodes        = module.dns.fqdns
  clients = {
    admin   = "spiffe://example.org/rr/admin"
    monitor = "spiffe://example.org/rr/monitor"
  }
  node_readable_clients = ["monitor"]

  # Tests and trials only: see "CAs: a choice you make".
  node_ca   = { generate = true }
  client_ca = { generate = true }
}
```

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.11 |
| aws | >= 6.0 |
| random | >= 3.9 |
| tls | >= 4.4 |

## Providers

| Name | Version |
| ---- | ------- |
| aws | >= 6.0 |
| tls | >= 4.4 |

## Resources

| Name | Type |
| ---- | ---- |
| [aws_kms_alias.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/kms_alias) | resource |
| [aws_kms_key.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/kms_key) | resource |
| [aws_secretsmanager_secret.ca_cert](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/secretsmanager_secret) | resource |
| [aws_secretsmanager_secret.ca_key](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/secretsmanager_secret) | resource |
| [aws_secretsmanager_secret.kek](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/secretsmanager_secret) | resource |
| [aws_secretsmanager_secret.leaf_cert](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/secretsmanager_secret) | resource |
| [aws_secretsmanager_secret.leaf_key](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/secretsmanager_secret) | resource |
| [aws_secretsmanager_secret_policy.ca_key](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/secretsmanager_secret_policy) | resource |
| [aws_secretsmanager_secret_version.ca_cert](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/secretsmanager_secret_version) | resource |
| [aws_secretsmanager_secret_version.ca_key](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/secretsmanager_secret_version) | resource |
| [aws_secretsmanager_secret_version.kek](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/secretsmanager_secret_version) | resource |
| [aws_secretsmanager_secret_version.leaf_cert](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/secretsmanager_secret_version) | resource |
| [aws_secretsmanager_secret_version.leaf_key](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/secretsmanager_secret_version) | resource |
| [tls_cert_request.leaf](https://registry.terraform.io/providers/hashicorp/tls/latest/docs/resources/cert_request) | resource |
| [tls_locally_signed_cert.leaf](https://registry.terraform.io/providers/hashicorp/tls/latest/docs/resources/locally_signed_cert) | resource |
| [tls_self_signed_cert.ca](https://registry.terraform.io/providers/hashicorp/tls/latest/docs/resources/self_signed_cert) | resource |
| [aws_caller_identity.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/caller_identity) | data source |
| [aws_iam_policy_document.ca_key](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.node](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_session_context.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_session_context) | data source |
| [aws_region.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/region) | data source |
| [tls_certificate.this](https://registry.terraform.io/providers/hashicorp/tls/latest/docs/data-sources/certificate) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| client\_ca | The CA that signs client certificates (tls\_ca). There is no default: choose one, as for node\_ca. { generate = true } makes the CA here, for tests and trials: whoever can read its key can make any client identity, admin included. A brought CA must be another CA than node\_ca, and should allow one intermediate (pathlen:1) for rr\_certgen intermediate. | ```object({ generate = optional(bool, false) cert_pem = optional(string) key_secret_arn = optional(string) })``` | n/a | yes |
| name | Name of the cluster. Names the secrets (`ratchet/<name>/...`) and the KMS alias. | `string` | n/a | yes |
| node\_ca | The CA that signs node certificates (peer\_tls\_ca). There is no default: choose one. { generate = true } makes the CA here, for tests and trials: its key lives in Secrets Manager, and whoever can read it can join the cluster as any node. { cert\_pem, key\_secret\_arn } brings a CA: its PEM certificate, and the ARN of a secret that holds its PEM private key. It should allow no intermediate CA below it (pathlen:0). | ```object({ generate = optional(bool, false) cert_pem = optional(string) key_secret_arn = optional(string) })``` | n/a | yes |
| nodes | Nodes to issue a certificate and a KEK for: a map of node name to the host that peers and clients dial. The host and port are the node's identity: the node id is a hash of host:port, so a host must never change while the node keeps its data. Usually the FQDNs from the dns module. | `map(string)` | n/a | yes |
| trust\_domain | SPIFFE trust domain of the node certificates: `spiffe://<trust_domain>/node/<host>:<port>`. | `string` | n/a | yes |
| ca\_key\_readers | IAM role or user ARNs that may read the key of a CA made here, besides the identity that runs Terraform. The secret's resource policy refuses every other principal, whatever its IAM policies allow. Give here any other role that runs plan or apply for this module. | `list(string)` | `[]` | no |
| ca\_validity\_hours | Lifetime of a CA that this module makes. A new CA means new certificates for every node and client. | `number` | `87600` | no |
| cert\_early\_renewal\_hours | Renew a certificate this long before it expires, on the next apply: run one apply in this window. The key stays the same. A running node reads the new certificate when its server restarts (see the README). | `number` | `720` | no |
| cert\_validity\_hours | Lifetime of node and client certificates. | `number` | `8760` | no |
| clients | Client certificates to issue: a map of name to SPIFFE ID, for example { monitor = "spiffe://example.org/rr/monitor", admin = "spiffe://example.org/rr/admin" }. The nodes read the clients named in node\_readable\_clients, for their health probe. A client gets its rights from an ACL rule, not from its certificate. | `map(string)` | `{}` | no |
| create\_kms\_key | Make the KMS key that encrypts the secrets, with rotation on. false uses kms\_key\_arn. | `bool` | `true` | no |
| key\_version | Version of the node and client private keys. Raise it to make new keys and certificates for all of them on the next apply. | `number` | `1` | no |
| kms\_key\_arn | KMS key that encrypts the secrets, when create\_kms\_key is false. | `string` | `null` | no |
| node\_readable\_clients | Names from clients whose certificate and key every node may read, for its health probe. | `list(string)` | `[]` | no |
| port | Port of the node listener (listen\_port in rr.conf). Part of each node's identity. | `number` | `7443` | no |
| recovery\_window\_in\_days | Days a deleted secret can be restored, 7 to 30, or 0 to delete at once. A node's data cannot be read without its KEK, so keep the default unless the data does not matter. | `number` | `30` | no |
| tags | Tags for every resource. | `map(string)` | `{}` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| ca\_cert\_secret\_arns | Secrets that hold the CA certificates: { nodes, clients }. |
| ca\_key\_readers | Principals that may read the key of a CA made here; empty when both CAs were brought. |
| certificate\_expiry | End date of each certificate (RFC 3339), by its path under secret\_name\_prefix: ca/nodes, ca/clients, node/<name> and client/<name>. The first apply within cert\_early\_renewal\_hours of a node or client certificate's end date renews it. A CA is never renewed here. |
| client\_ca\_cert\_pem | Certificate of the client CA (tls\_ca). |
| client\_secret\_arns | Secrets of each client, by client name: { cert, key }, both PEM. |
| kms\_key\_arn | KMS key that encrypts the secrets. Readers need kms:Decrypt on it. |
| node\_ca\_cert\_pem | Certificate of the node CA (peer\_tls\_ca, and the --ca of clients). |
| node\_certificate\_expiry | Earliest end date (RFC 3339) of what each node needs, by node name: its own certificate, the node CA and the client CA. Alarm on it. |
| node\_ids | SPIFFE ID of each node, `spiffe://<trust_domain>/node/<host>:<port>`, by node name. |
| node\_policy\_json | IAM policy for each node, by node name: read its own secrets, the CA certificates and the probe clients. Attach it to the instance role or the IRSA role. |
| node\_secret\_arns | Secrets of each node, by node name: { cert, key, kek }. cert and key are PEM; kek is 32 bytes in base64. |
| secret\_name\_prefix | Prefix of every secret of the cluster: `ratchet/<name>`. |
<!-- END_TF_DOCS -->
