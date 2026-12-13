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
There are three modes, and each CA picks its own:

| Mode | `node_ca` / `client_ca` | Where the CA key lives | Who signs |
|------|-------------------------|------------------------|-----------|
| Made here | `{ generate = true }` | a secret made here | the module, on apply |
| Brought | `{ cert_pem, key_secret_arn }` | a secret you made | the module, on apply |
| Offline | `{ cert_pem, offline = true }` | off AWS, where you keep it | you, from a CSR |

Use offline CAs in production: in the other two modes, whoever can read the key's secret, an
account admin included, holds the CA.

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

### Offline: `{ cert_pem, offline = true }`, for production

The module never holds the CA key, so nothing in AWS can sign for the CA. It still makes each node
and client key, as in the other modes: ephemerally, into its secret, never into the state. It
outputs a CSR for each one, you sign the CSRs where the CA key lives, with `rr_certgen` or your
own PKI, and give the certificates back in `signed_certificates`. The module stores them in the
`.../cert` secrets.

```hcl
module "pki" {
  # ...
  node_ca   = { cert_pem = file("nodes-ca.pem"), offline = true }
  client_ca = { cert_pem = file("clients-ca.pem"), offline = true }

  # Each signed/<path>/<name>.crt, keyed by its path: node/<name> or client/<name>. rr_certgen
  # also writes server-ca.crt next to a client certificate: leave it out.
  signed_certificates = {
    for f in fileset(path.root, "signed/*/*/*.crt") : dirname(trimprefix(f, "signed/")) => file("${path.root}/${f}")
    if basename(f) == "${basename(dirname(f))}.crt"
  }
}
```

Each apply goes like this:

1. Apply. A new node or client gets its key and a CSR. `certificates_to_sign` lists every path
   that needs a certificate, and `certificate_requests` gives, by path, the CSR, the URI SAN to
   sign for, the CA (`nodes` or `clients`) and the `rr_certgen` command that signs it.
2. Where the CA keys are, write the CSRs, then sign each one. Copy `nodes-ca.pem`,
   `nodes-ca.key`, `clients-ca.pem` and `clients-ca.key` into the folder, or change
   `--ca-cert` and `--ca-key` in the commands:

   ```sh
   terraform output -json certificate_requests > requests.json
   for p in $(terraform output -json certificates_to_sign | jq -r '.[]'); do
     mkdir -p "requests/$(dirname "$p")"
     jq -r --arg p "$p" '.[$p].csr_pem' requests.json > "requests/$p.csr"
     eval "$(jq -r --arg p "$p" '.[$p].command' requests.json)"
   done
   ```

   `rr_certgen` takes the identity from its options, never from the CSR, and writes
   `signed/<path>/<name>.crt`. It checks that each CSR is signed by its own key. It is in the
   server image too:
   `docker run --rm --user "$(id -u)" -v "$PWD:/w" -w /w --entrypoint rr_certgen ghcr.io/ratchet-relay/ratchet-server:v<version> ...`.
   With your own PKI, sign each CSR for its `uri`, as the only SAN, with `serverAuth` and
   `clientAuth` for a node and `clientAuth` for a client.
3. Bring `signed/` back to the Terraform folder and apply again. The certificates are stored,
   and `certificates_to_sign` is empty.

A node cannot start between the two applies: it has a key but no certificate, and
`node_certificate_expiry` gives it `null`. Add a node to the cluster only after the second apply.

Each certificate in `signed_certificates` is checked at plan: it must not be a CA, and its issuer,
or the issuer of the last certificate of a chain given after it, must be the subject of that
path's CA. A plan that fails these checks stops.

A certificate is stored only if it holds the public key of its CSR, which is the key in the
node's or client's secret. A certificate for another node, or for a key that was since replaced,
is left out, and its path stays in `certificates_to_sign`. Terraform cannot read a certificate's
SAN, so sign each CSR for its `uri`: the `rr_certgen` commands do.

Raising `key_version`, or changing a node's host or the port, makes new CSRs, so every certificate
under an offline CA must be signed again. The plan shows each `.../cert` secret version as
destroyed, but the old certificate stays in its secret (the provider never removes the current
version), so a running node keeps working. It no longer matches the new key, though: do not
restart a node until its new certificate is applied.

**AWS Private CA** keeps CA keys in an HSM and could sign without a person, but costs roughly $50
to $400 a month per CA, and it is not yet verified that it issues the URI SANs the server needs.
It is not offered here.

## Renewal and rotation

- A certificate is renewed with the same key on the first apply within `cert_early_renewal_hours`
  of its expiry, so run at least one apply in that window. Under an offline CA, that apply lists
  it in `certificates_to_sign` instead: sign its CSR again (it is the same while the key is) and
  apply the new certificate. Alarm on `certificates_to_sign` not being empty. A running node reads the new
  certificate when its server restarts: at `v0.1.0-rc.1`, `rr_ctl reload` (SIGHUP) reloads the
  TLS files only when their paths in `rr.conf` change (ratchet-server issue 118).
- `certificate_expiry` gives each certificate's end date, and `node_certificate_expiry` the
  earliest one that each node depends on, for an alarm. A CA is never renewed here.
- Raising `key_version` makes new keys and certificates for every node and client. CA keys and
  KEKs do not change. Under an offline CA, every certificate must then be signed again (see
  above).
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

  # Tests and trials only: see "CAs: a choice you make". In production, use offline CAs.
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
| terraform | n/a |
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
| [terraform_data.request_time](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [tls_cert_request.leaf](https://registry.terraform.io/providers/hashicorp/tls/latest/docs/resources/cert_request) | resource |
| [tls_locally_signed_cert.leaf](https://registry.terraform.io/providers/hashicorp/tls/latest/docs/resources/locally_signed_cert) | resource |
| [tls_self_signed_cert.ca](https://registry.terraform.io/providers/hashicorp/tls/latest/docs/resources/self_signed_cert) | resource |
| [aws_caller_identity.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/caller_identity) | data source |
| [aws_iam_policy_document.ca_key](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.node](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_session_context.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_session_context) | data source |
| [aws_region.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/region) | data source |
| [tls_certificate.ca](https://registry.terraform.io/providers/hashicorp/tls/latest/docs/data-sources/certificate) | data source |
| [tls_certificate.leaf](https://registry.terraform.io/providers/hashicorp/tls/latest/docs/data-sources/certificate) | data source |
| [tls_certificate.offline_ca](https://registry.terraform.io/providers/hashicorp/tls/latest/docs/data-sources/certificate) | data source |
| [tls_certificate.signed](https://registry.terraform.io/providers/hashicorp/tls/latest/docs/data-sources/certificate) | data source |
| [tls_certificate.signed_chain_end](https://registry.terraform.io/providers/hashicorp/tls/latest/docs/data-sources/certificate) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| client\_ca | The CA that signs client certificates (tls\_ca). There is no default: choose one, as for node\_ca. { generate = true } makes the CA here, for tests and trials: whoever can read its key can make any client identity, admin included. A brought CA must be another CA than node\_ca, and should allow one intermediate (pathlen:1) for rr\_certgen intermediate. With { cert\_pem, offline = true } the module never holds the key, as for node\_ca. | ```object({ generate = optional(bool, false) cert_pem = optional(string) key_secret_arn = optional(string) offline = optional(bool, false) })``` | n/a | yes |
| name | Name of the cluster. Names the secrets (`ratchet/<name>/...`) and the KMS alias. | `string` | n/a | yes |
| node\_ca | The CA that signs node certificates (peer\_tls\_ca). There is no default: choose one. { generate = true } makes the CA here, for tests and trials: its key lives in Secrets Manager, and whoever can read it can join the cluster as any node. { cert\_pem, key\_secret\_arn } brings a CA: its PEM certificate, and the ARN of a secret that holds its PEM private key. { cert\_pem, offline = true } keeps the CA key out of AWS: the module outputs a CSR for each node, you sign it where the key lives, and give the certificate back in signed\_certificates. For production. A brought or offline CA should allow no intermediate CA below it (pathlen:0). | ```object({ generate = optional(bool, false) cert_pem = optional(string) key_secret_arn = optional(string) offline = optional(bool, false) })``` | n/a | yes |
| nodes | Nodes to issue a certificate and a KEK for: a map of node name to the host that peers and clients dial. The host and port are the node's identity: the node id is a hash of host:port, so a host must never change while the node keeps its data. Usually the FQDNs from the dns module. | `map(string)` | n/a | yes |
| trust\_domain | SPIFFE trust domain of the node certificates: `spiffe://<trust_domain>/node/<host>:<port>`. | `string` | n/a | yes |
| ca\_key\_readers | IAM role or user ARNs that may read the key of a CA made here, besides the identity that runs Terraform. The secret's resource policy refuses every other principal, whatever its IAM policies allow. Give here any other role that runs plan or apply for this module. | `list(string)` | `[]` | no |
| ca\_validity\_hours | Lifetime of a CA that this module makes. A new CA means new certificates for every node and client. | `number` | `87600` | no |
| cert\_early\_renewal\_hours | Renew a certificate this long before it expires, on the next apply: run one apply in this window. The key stays the same. Under an offline CA, the certificate is listed in certificates\_to\_sign from then on instead. A running node reads the new certificate when its server restarts (see the README). | `number` | `720` | no |
| cert\_validity\_hours | Lifetime of node and client certificates. Under an offline CA, the CA that signs sets it; the rr\_certgen command in certificate\_requests asks for this many hours, in whole days. | `number` | `8760` | no |
| clients | Client certificates to issue: a map of name to SPIFFE ID, for example { monitor = "spiffe://example.org/rr/monitor", admin = "spiffe://example.org/rr/admin" }. The nodes read the clients named in node\_readable\_clients, for their health probe. A client gets its rights from an ACL rule, not from its certificate. | `map(string)` | `{}` | no |
| create\_kms\_key | Make the KMS key that encrypts the secrets, with rotation on. false uses kms\_key\_arn. | `bool` | `true` | no |
| key\_version | Version of the node and client private keys. Raise it to make new keys and certificates for all of them on the next apply. Under an offline CA, the certificates must then be signed again: see the README. | `number` | `1` | no |
| kms\_key\_arn | KMS key that encrypts the secrets, when create\_kms\_key is false. | `string` | `null` | no |
| node\_readable\_clients | Names from clients whose certificate and key every node may read, for its health probe. | `list(string)` | `[]` | no |
| port | Port of the node listener (listen\_port in rr.conf). Part of each node's identity. | `number` | `7443` | no |
| recovery\_window\_in\_days | Days a deleted secret can be restored, 7 to 30, or 0 to delete at once. A node's data cannot be read without its KEK, so keep the default unless the data does not matter. | `number` | `30` | no |
| signed\_certificates | Certificates signed offline, for the nodes and clients under an offline CA: a map of PEM by path, node/<name> or client/<name>, the keys of certificate\_requests. The PEM may hold the chain after the certificate; the chain must end at the CA of that path. A certificate is stored only if it holds the public key of its current CSR; until then its path is in certificates\_to\_sign. See the README. | `map(string)` | `{}` | no |
| tags | Tags for every resource. | `map(string)` | `{}` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| ca\_cert\_secret\_arns | Secrets that hold the CA certificates: { nodes, clients }. |
| ca\_key\_readers | Principals that may read the key of a CA made here; empty when both CAs were brought. |
| certificate\_expiry | End date of each stored certificate (RFC 3339), by its path under secret\_name\_prefix: ca/nodes, ca/clients, node/<name> and client/<name>. The first apply within cert\_early\_renewal\_hours of a node or client certificate's end date renews it, except under an offline CA (see certificates\_to\_sign). A CA is never renewed here. |
| certificate\_requests | Under an offline CA, by path (node/<name>, client/<name>): { csr\_pem, uri, ca, command }. Sign csr\_pem with the CA named by ca (nodes or clients) for the URI SAN uri; command is the rr\_certgen line that does it, reading requests/<path>.csr and writing signed/<path>/<name>.crt. Empty for the other modes. |
| certificates\_to\_sign | Paths under an offline CA to sign and give back in signed\_certificates: those with no stored certificate for the key of their current CSR (a new node or client, new keys, or a certificate given for another key), and those within cert\_early\_renewal\_hours of their end, in path order. Empty when nothing is due. |
| client\_ca\_cert\_pem | Certificate of the client CA (tls\_ca). |
| client\_secret\_arns | Secrets of each client, by client name: { cert, key }, both PEM. |
| kms\_key\_arn | KMS key that encrypts the secrets. Readers need kms:Decrypt on it. |
| node\_ca\_cert\_pem | Certificate of the node CA (peer\_tls\_ca, and the --ca of clients). |
| node\_certificate\_expiry | Earliest end date (RFC 3339) of what each node needs, by node name: its own certificate, the node CA and the client CA. Alarm on it. null while the node's certificate waits to be signed under an offline CA. |
| node\_ids | SPIFFE ID of each node, `spiffe://<trust_domain>/node/<host>:<port>`, by node name. |
| node\_policy\_json | IAM policy for each node, by node name: read its own secrets, the CA certificates and the probe clients. Attach it to the instance role or the IRSA role. |
| node\_secret\_arns | Secrets of each node, by node name: { cert, key, kek }. cert and key are PEM; kek is 32 bytes in base64. |
| secret\_name\_prefix | Prefix of every secret of the cluster: `ratchet/<name>`. |
<!-- END_TF_DOCS -->
