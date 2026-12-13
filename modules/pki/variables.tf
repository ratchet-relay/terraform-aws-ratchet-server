variable "name" {
  description = "Name of the cluster. Names the secrets (`ratchet/<name>/...`) and the KMS alias."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{0,31}$", var.name))
    error_message = "name must be 1 to 32 lowercase letters, digits or '-', starting with a letter or digit."
  }
}

variable "trust_domain" {
  description = "SPIFFE trust domain of the node certificates: `spiffe://<trust_domain>/node/<host>:<port>`."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9._-]+$", var.trust_domain))
    error_message = "trust_domain must be letters, digits, '.', '_' or '-' (the rule of rr_certgen node)."
  }
}

variable "nodes" {
  description = <<-EOT
    Nodes to issue a certificate and a KEK for: a map of node name to the host that peers and
    clients dial. The host and port are the node's identity: the node id is a hash of host:port,
    so a host must never change while the node keeps its data. Usually the FQDNs from the dns
    module.
  EOT
  type        = map(string)

  validation {
    condition     = alltrue([for k in keys(var.nodes) : can(regex("^[a-z0-9][a-z0-9-]{0,62}$", k))])
    error_message = "Each node name must be 1 to 63 lowercase letters, digits or '-'."
  }

  validation {
    condition = alltrue([
      for h in values(var.nodes) :
      can(regex("^[A-Za-z0-9._-]+$", h)) && length(h) <= 253 && h != "0.0.0.0"
    ])
    error_message = "Each host must be 1 to 253 letters, digits, '.', '_' or '-', and not 0.0.0.0."
  }
}

variable "port" {
  description = "Port of the node listener (listen_port in rr.conf). Part of each node's identity."
  type        = number
  default     = 7443

  validation {
    condition     = var.port >= 1 && var.port <= 65535 && floor(var.port) == var.port
    error_message = "port must be 1 to 65535."
  }
}

variable "clients" {
  description = <<-EOT
    Client certificates to issue: a map of name to SPIFFE ID, for example
    { monitor = "spiffe://example.org/rr/monitor", admin = "spiffe://example.org/rr/admin" }.
    The nodes read the clients named in node_readable_clients, for their health probe. A client
    gets its rights from an ACL rule, not from its certificate.
  EOT
  type        = map(string)
  default     = {}

  validation {
    condition     = alltrue([for k in keys(var.clients) : can(regex("^[a-z0-9][a-z0-9-]{0,62}$", k))])
    error_message = "Each client name must be 1 to 63 lowercase letters, digits or '-'."
  }

  validation {
    condition = alltrue([
      for id in values(var.clients) :
      can(regex("^spiffe://[^/]+/.+", id)) && !can(regex("^spiffe://[^/]+/node/", id)) && length(id) <= 2048
    ])
    error_message = "Each client ID must be a SPIFFE ID with a path, at most 2048 bytes, outside the reserved path /node/."
  }
}

variable "node_readable_clients" {
  description = "Names from clients whose certificate and key every node may read, for its health probe."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for c in var.node_readable_clients : contains(keys(var.clients), c)])
    error_message = "Each name in node_readable_clients must be a key of clients."
  }
}

variable "node_ca" {
  description = <<-EOT
    The CA that signs node certificates (peer_tls_ca). There is no default: choose one.
    { generate = true } makes the CA here, for tests and trials: its key lives in Secrets
    Manager, and whoever can read it can join the cluster as any node.
    { cert_pem, key_secret_arn } brings a CA: its PEM certificate, and the ARN of a secret that
    holds its PEM private key. { cert_pem, offline = true } keeps the CA key out of AWS: the
    module outputs a CSR for each node, you sign it where the key lives, and give the
    certificate back in signed_certificates. For production. A brought or offline CA should
    allow no intermediate CA below it (pathlen:0).
  EOT
  type = object({
    generate       = optional(bool, false)
    cert_pem       = optional(string)
    key_secret_arn = optional(string)
    offline        = optional(bool, false)
  })
  nullable = false

  validation {
    condition = (
      (var.node_ca.generate ? 1 : 0) + (var.node_ca.key_secret_arn != null ? 1 : 0) + (var.node_ca.offline ? 1 : 0) == 1 &&
      (var.node_ca.cert_pem == null) == var.node_ca.generate
    )
    error_message = "node_ca needs exactly one of: generate = true; cert_pem and key_secret_arn; cert_pem and offline = true."
  }
}

variable "client_ca" {
  description = <<-EOT
    The CA that signs client certificates (tls_ca). There is no default: choose one, as for
    node_ca. { generate = true } makes the CA here, for tests and trials: whoever can read its
    key can make any client identity, admin included. A brought CA must be another CA than
    node_ca, and should allow one intermediate (pathlen:1) for rr_certgen intermediate. With
    { cert_pem, offline = true } the module never holds the key, as for node_ca.
  EOT
  type = object({
    generate       = optional(bool, false)
    cert_pem       = optional(string)
    key_secret_arn = optional(string)
    offline        = optional(bool, false)
  })
  nullable = false

  validation {
    condition = (
      (var.client_ca.generate ? 1 : 0) + (var.client_ca.key_secret_arn != null ? 1 : 0) + (var.client_ca.offline ? 1 : 0) == 1 &&
      (var.client_ca.cert_pem == null) == var.client_ca.generate
    )
    error_message = "client_ca needs exactly one of: generate = true; cert_pem and key_secret_arn; cert_pem and offline = true."
  }
}

variable "signed_certificates" {
  description = <<-EOT
    Certificates signed offline, for the nodes and clients under an offline CA: a map of PEM by
    path, node/<name> or client/<name>, the keys of certificate_requests. The PEM may hold the
    chain after the certificate; the chain must end at the CA of that path. A certificate is
    stored only if it holds the public key of its current CSR; until then its path is in
    certificates_to_sign. See the README.
  EOT
  type        = map(string)
  default     = {}
  nullable    = false

  validation {
    condition = alltrue([
      for k in keys(var.signed_certificates) : (
        (startswith(k, "node/") && contains(keys(var.nodes), trimprefix(k, "node/")) && var.node_ca.offline) ||
        (startswith(k, "client/") && contains(keys(var.clients), trimprefix(k, "client/")) && var.client_ca.offline)
      )
    ])
    error_message = "Each key of signed_certificates must be node/<name> of a node, with node_ca offline, or client/<name> of a client, with client_ca offline."
  }

  validation {
    condition     = alltrue([for pem in values(var.signed_certificates) : length(regexall("-----BEGIN CERTIFICATE-----[^-]+-----END CERTIFICATE-----", pem)) > 0])
    error_message = "Each value of signed_certificates must hold a PEM certificate."
  }
}

variable "ca_key_readers" {
  description = <<-EOT
    IAM role or user ARNs that may read the key of a CA made here, besides the identity that runs
    Terraform. The secret's resource policy refuses every other principal, whatever its IAM
    policies allow. Give here any other role that runs plan or apply for this module.
  EOT
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for a in var.ca_key_readers : can(regex("^arn:aws[a-z-]*:iam::[0-9]{12}:(role|user)/.+", a))])
    error_message = "Each reader must be an IAM role or user ARN."
  }
}

variable "ca_validity_hours" {
  description = "Lifetime of a CA that this module makes. A new CA means new certificates for every node and client."
  type        = number
  default     = 87600
}

variable "cert_validity_hours" {
  description = "Lifetime of node and client certificates. Under an offline CA, the CA that signs sets it; the rr_certgen command in certificate_requests asks for this many hours, in whole days."
  type        = number
  default     = 8760
}

variable "cert_early_renewal_hours" {
  description = "Renew a certificate this long before it expires, on the next apply: run one apply in this window. The key stays the same. Under an offline CA, the certificate is listed in certificates_to_sign from then on instead. A running node reads the new certificate when its server restarts (see the README)."
  type        = number
  default     = 720
}

variable "key_version" {
  description = "Version of the node and client private keys. Raise it to make new keys and certificates for all of them on the next apply. Under an offline CA, the certificates must then be signed again: see the README."
  type        = number
  default     = 1
}

variable "create_kms_key" {
  description = "Make the KMS key that encrypts the secrets, with rotation on. false uses kms_key_arn."
  type        = bool
  default     = true
}

variable "kms_key_arn" {
  description = "KMS key that encrypts the secrets, when create_kms_key is false."
  type        = string
  default     = null

  validation {
    condition     = var.create_kms_key == (var.kms_key_arn == null)
    error_message = "Give kms_key_arn exactly when create_kms_key is false."
  }
}

variable "recovery_window_in_days" {
  description = <<-EOT
    Days a deleted secret can be restored, 7 to 30, or 0 to delete at once. A node's data cannot be
    read without its KEK, so keep the default unless the data does not matter.
  EOT
  type        = number
  default     = 30

  validation {
    condition     = var.recovery_window_in_days == 0 || (var.recovery_window_in_days >= 7 && var.recovery_window_in_days <= 30)
    error_message = "recovery_window_in_days must be 0 or 7 to 30."
  }
}

variable "tags" {
  description = "Tags for every resource."
  type        = map(string)
  default     = {}
}
