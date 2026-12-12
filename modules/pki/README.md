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
  of its expiry. Nodes read it after `rr_ctl reload` (SIGHUP).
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

## Inputs

| Name | Default | Description |
|------|---------|-------------|
| `name` | | Cluster name: `ratchet/<name>/` and `alias/ratchet-<name>`. |
| `trust_domain` | | SPIFFE trust domain of the node certificates. |
| `nodes` | | Map of node name to the host that peers and clients dial. |
| `port` | `7443` | Listener port, part of each node's identity. |
| `clients` | `{}` | Map of client name to SPIFFE ID. `/node/` paths are refused. |
| `node_readable_clients` | `[]` | Clients that every node may read, for its health probe. |
| `node_ca`, `client_ca` | | `{ generate = true }` to make the CA here, or `{ cert_pem, key_secret_arn }` to bring one. |
| `ca_key_readers` | `[]` | IAM role or user ARNs that may read a CA key made here, besides the identity that runs Terraform. |
| `ca_validity_hours` | `87600` | Lifetime of a CA made here. |
| `cert_validity_hours` | `8760` | Lifetime of node and client certificates. |
| `cert_early_renewal_hours` | `720` | Renew this long before expiry. |
| `key_version` | `1` | Raise to replace every node and client key. |
| `create_kms_key` | `true` | Make the KMS key; `false` uses `kms_key_arn`. |
| `kms_key_arn` | `null` | KMS key when `create_kms_key` is `false`. |
| `recovery_window_in_days` | `30` | 0, or 7 to 30. |
| `tags` | `{}` | Tags for every resource. |

## Outputs

`secret_name_prefix`, `kms_key_arn`, `ca_key_readers`, `node_ids`, `node_ca_cert_pem`, `client_ca_cert_pem`,
`ca_cert_secret_arns`, `node_secret_arns` (`{ cert, key, kek }` by node), `client_secret_arns`
(`{ cert, key }` by client), `node_policy_json` (by node).
