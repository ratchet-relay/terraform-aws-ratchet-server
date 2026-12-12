# Certificates, keys and KEKs for a Ratchet Relay cluster, kept in Secrets Manager.
#
# No private key or KEK is ever in the Terraform state. Each one is made by an ephemeral resource,
# written to its secret with a write-only argument, and read back from the secret, ephemerally,
# to sign. Signing with the stored key, never the freshly made one, means a certificate always
# matches the key in its secret, even when an apply stops halfway.

data "aws_region" "current" {}

locals {
  prefix = "ratchet/${var.name}"

  kms_key_arn = var.create_kms_key ? aws_kms_key.this[0].arn : var.kms_key_arn

  # The identity of a node: one URI SAN, the address that peers dial and redirects name.
  node_ids = { for k, host in var.nodes : k => "spiffe://${var.trust_domain}/node/${host}:${var.port}" }

  # The node CA allows no intermediate. The client CA allows one, for rr_certgen intermediate.
  cas = {
    nodes = {
      given   = var.node_ca.generate ? null : { cert_pem = var.node_ca.cert_pem, key_secret_arn = var.node_ca.key_secret_arn }
      cn      = "rr node ca ${var.name}"
      pathlen = 0
    }
    clients = {
      given   = var.client_ca.generate ? null : { cert_pem = var.client_ca.cert_pem, key_secret_arn = var.client_ca.key_secret_arn }
      cn      = "rr client ca ${var.name}"
      pathlen = 1
    }
  }
  generated_cas = { for k, ca in local.cas : k => ca if ca.given == null }

  # Every certificate below a CA, keyed by its secret path.
  leaves = merge(
    {
      for k, host in var.nodes : "node/${k}" => {
        ca   = "nodes"
        uri  = local.node_ids[k]
        cn   = "rr node ${host}"
        uses = ["digital_signature", "server_auth", "client_auth"]
      }
    },
    {
      for k, id in var.clients : "client/${k}" => {
        ca   = "clients"
        uri  = id
        cn   = "rr client ${k}"
        uses = ["digital_signature", "client_auth"]
      }
    },
  )
}

# ---------------------------------------------------------------------------------------------
# KMS key for every secret of the cluster.

resource "aws_kms_key" "this" {
  count = var.create_kms_key ? 1 : 0

  description             = "Ratchet Relay ${var.name}: certificates, keys and KEKs"
  enable_key_rotation     = true
  deletion_window_in_days = 30
  tags                    = var.tags
}

resource "aws_kms_alias" "this" {
  count = var.create_kms_key ? 1 : 0

  name          = "alias/ratchet-${var.name}"
  target_key_id = aws_kms_key.this[0].key_id
}

# ---------------------------------------------------------------------------------------------
# CAs. A CA made here has its key only in Secrets Manager; a given CA has its key in the given
# secret. Either way, signing reads the key from the secret.

ephemeral "tls_private_key" "ca" {
  for_each = local.generated_cas

  algorithm   = "ECDSA"
  ecdsa_curve = "P256"
}

resource "aws_secretsmanager_secret" "ca_key" {
  for_each = local.generated_cas

  name                    = "${local.prefix}/ca/${each.key}/key"
  description             = "Private key of the ${each.key} CA of Ratchet Relay ${var.name} (PEM)"
  kms_key_id              = local.kms_key_arn
  recovery_window_in_days = var.recovery_window_in_days
  tags                    = var.tags
}

# Only the identity that runs Terraform, and ca_key_readers, may read or replace a CA key made
# here: whoever reads the client CA key can sign any client identity, admin included, and the
# server cannot revoke a certificate. The policy denies; it grants nothing. It does not deny
# changing the policy itself, so that an account admin cannot be locked out: such a change is
# a deliberate act that CloudTrail records.
data "aws_caller_identity" "current" {
  count = length(local.generated_cas) > 0 ? 1 : 0
}

# The role behind an assumed-role session, which is what aws:PrincipalArn matches.
data "aws_iam_session_context" "current" {
  count = length(local.generated_cas) > 0 ? 1 : 0

  arn = data.aws_caller_identity.current[0].arn
}

locals {
  ca_key_readers = length(local.generated_cas) > 0 ? distinct(concat([data.aws_iam_session_context.current[0].issuer_arn], var.ca_key_readers)) : []
}

data "aws_iam_policy_document" "ca_key" {
  for_each = local.generated_cas

  statement {
    sid    = "OnlyCaKeyReaders"
    effect = "Deny"
    actions = [
      "secretsmanager:GetSecretValue",
      "secretsmanager:PutSecretValue",
      "secretsmanager:UpdateSecret",
    ]
    resources = ["*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "ArnNotLike"
      variable = "aws:PrincipalArn"
      values   = local.ca_key_readers
    }
  }
}

resource "aws_secretsmanager_secret_policy" "ca_key" {
  for_each = local.generated_cas

  secret_arn = aws_secretsmanager_secret.ca_key[each.key].arn
  policy     = data.aws_iam_policy_document.ca_key[each.key].json
}

resource "aws_secretsmanager_secret_version" "ca_key" {
  for_each = local.generated_cas

  secret_id                = aws_secretsmanager_secret.ca_key[each.key].id
  secret_string_wo         = ephemeral.tls_private_key.ca[each.key].private_key_pem
  secret_string_wo_version = 1
}

locals {
  ca_key_refs = merge(
    { for k, ca in local.cas : k => { secret_id = ca.given.key_secret_arn, version_id = null } if ca.given != null },
    { for k, v in aws_secretsmanager_secret_version.ca_key : k => { secret_id = v.secret_id, version_id = v.version_id } },
  )
}

ephemeral "aws_secretsmanager_secret_version" "ca_key" {
  for_each = local.cas

  secret_id  = local.ca_key_refs[each.key].secret_id
  version_id = local.ca_key_refs[each.key].version_id
}

resource "tls_self_signed_cert" "ca" {
  for_each = local.generated_cas

  private_key_pem_wo         = ephemeral.aws_secretsmanager_secret_version.ca_key[each.key].secret_string
  private_key_pem_wo_version = 1

  subject {
    common_name = each.value.cn
  }

  is_ca_certificate     = true
  max_path_length       = each.value.pathlen
  allowed_uses          = ["cert_signing", "crl_signing"]
  set_subject_key_id    = true
  validity_period_hours = var.ca_validity_hours

  lifecycle {
    replace_triggered_by = [aws_secretsmanager_secret_version.ca_key[each.key]]
  }
}

locals {
  ca_cert_pem = merge(
    { for k, ca in local.cas : k => ca.given.cert_pem if ca.given != null },
    { for k, c in tls_self_signed_cert.ca : k => c.cert_pem },
  )
}

# The CA certificates are public, but the nodes read them with everything else.
resource "aws_secretsmanager_secret" "ca_cert" {
  for_each = local.cas

  name                    = "${local.prefix}/ca/${each.key}/cert"
  description             = "Certificate of the ${each.key} CA of Ratchet Relay ${var.name} (PEM)"
  kms_key_id              = local.kms_key_arn
  recovery_window_in_days = var.recovery_window_in_days
  tags                    = var.tags
}

resource "aws_secretsmanager_secret_version" "ca_cert" {
  for_each = local.cas

  secret_id     = aws_secretsmanager_secret.ca_cert[each.key].id
  secret_string = local.ca_cert_pem[each.key]
}

# ---------------------------------------------------------------------------------------------
# Node and client certificates: key first, then the certificate, signed with the stored keys.

ephemeral "tls_private_key" "leaf" {
  for_each = local.leaves

  algorithm   = "ECDSA"
  ecdsa_curve = "P256"
}

resource "aws_secretsmanager_secret" "leaf_key" {
  for_each = local.leaves

  name                    = "${local.prefix}/${each.key}/key"
  description             = "Private key of ${each.value.uri} (PEM)"
  kms_key_id              = local.kms_key_arn
  recovery_window_in_days = var.recovery_window_in_days
  tags                    = var.tags
}

resource "aws_secretsmanager_secret_version" "leaf_key" {
  for_each = local.leaves

  secret_id                = aws_secretsmanager_secret.leaf_key[each.key].id
  secret_string_wo         = ephemeral.tls_private_key.leaf[each.key].private_key_pem
  secret_string_wo_version = var.key_version
}

ephemeral "aws_secretsmanager_secret_version" "leaf_key" {
  for_each = local.leaves

  secret_id  = aws_secretsmanager_secret_version.leaf_key[each.key].secret_id
  version_id = aws_secretsmanager_secret_version.leaf_key[each.key].version_id
}

resource "tls_cert_request" "leaf" {
  for_each = local.leaves

  private_key_pem_wo         = ephemeral.aws_secretsmanager_secret_version.leaf_key[each.key].secret_string
  private_key_pem_wo_version = var.key_version

  subject {
    common_name = each.value.cn
  }

  uris = [each.value.uri]

  lifecycle {
    replace_triggered_by = [aws_secretsmanager_secret_version.leaf_key[each.key]]
  }
}

resource "tls_locally_signed_cert" "leaf" {
  for_each = local.leaves

  cert_request_pem              = tls_cert_request.leaf[each.key].cert_request_pem
  ca_cert_pem                   = local.ca_cert_pem[each.value.ca]
  ca_private_key_pem_wo         = ephemeral.aws_secretsmanager_secret_version.ca_key[each.value.ca].secret_string
  ca_private_key_pem_wo_version = 1

  allowed_uses          = each.value.uses
  set_subject_key_id    = true
  validity_period_hours = var.cert_validity_hours
  early_renewal_hours   = var.cert_early_renewal_hours
}

resource "aws_secretsmanager_secret" "leaf_cert" {
  for_each = local.leaves

  name                    = "${local.prefix}/${each.key}/cert"
  description             = "Certificate of ${each.value.uri} (PEM)"
  kms_key_id              = local.kms_key_arn
  recovery_window_in_days = var.recovery_window_in_days
  tags                    = var.tags
}

resource "aws_secretsmanager_secret_version" "leaf_cert" {
  for_each = local.leaves

  secret_id     = aws_secretsmanager_secret.leaf_cert[each.key].id
  secret_string = tls_locally_signed_cert.leaf[each.key].cert_pem
}

# ---------------------------------------------------------------------------------------------
# One KEK per node: 32 random bytes, stored as base64. A node rewraps the keys it receives under
# its own KEK, so nodes do not share one. It is written once and never rotated here: a node
# cannot read its data without the KEK it was written with.

ephemeral "random_bytes" "kek" {
  for_each = var.nodes

  length = 32
}

resource "aws_secretsmanager_secret" "kek" {
  for_each = var.nodes

  name                    = "${local.prefix}/node/${each.key}/kek"
  description             = "KEK of Ratchet Relay node ${local.node_ids[each.key]}: 32 bytes, base64"
  kms_key_id              = local.kms_key_arn
  recovery_window_in_days = var.recovery_window_in_days
  tags                    = var.tags
}

resource "aws_secretsmanager_secret_version" "kek" {
  for_each = var.nodes

  secret_id                = aws_secretsmanager_secret.kek[each.key].id
  secret_string_wo         = ephemeral.random_bytes.kek[each.key].base64
  secret_string_wo_version = 1
}

# ---------------------------------------------------------------------------------------------
# What each node may read: its own files, both CA certificates and the probe clients.

data "aws_iam_policy_document" "node" {
  for_each = var.nodes

  statement {
    sid     = "ReadRatchetSecrets"
    actions = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
    resources = concat(
      [
        aws_secretsmanager_secret.leaf_cert["node/${each.key}"].arn,
        aws_secretsmanager_secret.leaf_key["node/${each.key}"].arn,
        aws_secretsmanager_secret.kek[each.key].arn,
      ],
      [for k in keys(local.cas) : aws_secretsmanager_secret.ca_cert[k].arn],
      flatten([
        for c in var.node_readable_clients : [
          aws_secretsmanager_secret.leaf_cert["client/${c}"].arn,
          aws_secretsmanager_secret.leaf_key["client/${c}"].arn,
        ]
      ]),
    )
  }

  statement {
    sid       = "DecryptRatchetSecrets"
    actions   = ["kms:Decrypt"]
    resources = [local.kms_key_arn]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["secretsmanager.${data.aws_region.current.region}.amazonaws.com"]
    }
  }
}

# ---------------------------------------------------------------------------------------------
# When the certificates expire, read from each certificate itself: the date that TLS checks, in
# UTC. The tls resources' own validity_end_time is in the local time of whoever ran Terraform.

data "tls_certificate" "this" {
  for_each = merge(
    { for k, pem in local.ca_cert_pem : "ca/${k}" => pem },
    { for k, c in tls_locally_signed_cert.leaf : k => c.cert_pem },
  )

  content = each.value
}

locals {
  certificate_expiry = { for k, c in data.tls_certificate.this : k => c.certificates[0].not_after }

  # What a node needs to keep working: its own certificate, the node CA that its peers check it
  # against, and the client CA that its clients are checked against. The earliest end date wins.
  node_expiry_candidates = {
    for k in keys(var.nodes) : k => [for c in ["node/${k}", "ca/nodes", "ca/clients"] : local.certificate_expiry[c]]
  }
  node_certificate_expiry = {
    for k, ts in local.node_expiry_candidates : k => [
      for t in ts : t if alltrue([for u in ts : timecmp(t, u) <= 0])
    ][0]
  }
}
