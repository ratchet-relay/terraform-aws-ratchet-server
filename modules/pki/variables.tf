variable "name" {
  description = "Name of the cluster. Names the secrets (ratchet/<name>/...) and the KMS alias."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{0,31}$", var.name))
    error_message = "name must be 1 to 32 lowercase letters, digits or '-', starting with a letter or digit."
  }
}

variable "trust_domain" {
  description = "SPIFFE trust domain of the node certificates: spiffe://<trust_domain>/node/<host>:<port>."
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
    The CA that signs node certificates (peer_tls_ca). null makes one: its key is generated
    ephemerally and kept only in Secrets Manager. To bring your own, give its PEM certificate and
    the ARN of a secret whose string is its PEM private key. It should allow no intermediate CA
    below it (pathlen:0).
  EOT
  type = object({
    cert_pem       = string
    key_secret_arn = string
  })
  default = null
}

variable "client_ca" {
  description = <<-EOT
    The CA that signs client certificates (tls_ca). null makes one, as for node_ca. To bring your
    own, give its PEM certificate and the ARN of a secret that holds its PEM private key. It must
    be another CA than node_ca, and should allow one intermediate (pathlen:1) for
    rr_certgen intermediate.
  EOT
  type = object({
    cert_pem       = string
    key_secret_arn = string
  })
  default = null
}

variable "ca_validity_hours" {
  description = "Lifetime of a CA that this module makes. A new CA means new certificates for every node and client."
  type        = number
  default     = 87600
}

variable "cert_validity_hours" {
  description = "Lifetime of node and client certificates."
  type        = number
  default     = 8760
}

variable "cert_early_renewal_hours" {
  description = "Renew a certificate this long before it expires, on the next apply. The key stays the same. A node reads the new certificate after rr_ctl reload."
  type        = number
  default     = 720
}

variable "key_version" {
  description = "Version of the node and client private keys. Raise it to make new keys and certificates for all of them on the next apply."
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
