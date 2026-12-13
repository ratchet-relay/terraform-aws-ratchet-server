variable "name" {
  description = "Name of the cluster."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{0,31}$", var.name))
    error_message = "name must be 1 to 32 lowercase letters, digits or '-', starting with a letter or digit."
  }
}

variable "node_name" {
  description = "Name of this node, as in the pki and dns modules."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{0,62}$", var.node_name))
    error_message = "node_name must be 1 to 63 lowercase letters, digits or '-'."
  }
}

variable "host" {
  description = "The name that peers and clients dial: the node's FQDN from the dns module, as in its certificate."
  type        = string
}

variable "port" {
  description = "Port of the node listener (listen_port), as in its certificate."
  type        = number
  default     = 7443

  validation {
    condition     = var.port >= 1 && var.port <= 65535 && floor(var.port) == var.port
    error_message = "port must be 1 to 65535."
  }
}

variable "role" {
  description = "standalone (one node, no cluster), clustered, or read_replica (serves consumers, never votes). A read replica runs with server_role = clustered, as the server takes no read_replica role yet: found_cluster joins it with add-node --read-only."
  type        = string
  default     = "clustered"

  validation {
    condition     = contains(["standalone", "clustered", "read_replica"], var.role)
    error_message = "role must be standalone, clustered or read_replica."
  }
}

variable "image" {
  description = "Server image with a fixed version or digest, for example ghcr.io/ratchet-relay/ratchet-server:v0.1.0. A change replaces the instance."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9.-]+(:[0-9]+)?/[a-z0-9._/-]+(:[A-Za-z0-9._-]+|@sha256:[0-9a-f]{64})$", var.image))
    error_message = "image must name a registry, a repository and a tag or a sha256 digest."
  }

  validation {
    condition     = !endswith(var.image, ":latest")
    error_message = "Pin a version or a digest, not latest: a new image may need a wiped data folder."
  }
}

variable "subnet_id" {
  description = "Subnet of the node. Its availability zone is the node's zone in rr.conf, and the data volume is made there."
  type        = string
}

variable "security_group_ids" {
  description = "Security groups of the node, such as the one from the security_groups module."
  type        = list(string)
}

variable "private_ip" {
  description = "Fixed private IP of the node, or null to take one from the subnet. Either way it stays across instance replacements."
  type        = string
  default     = null
}

variable "instance_type" {
  description = "Instance type. Graviton (arm64) and x86_64 both work: the image is built for both, and the AMI follows the type."
  type        = string
  default     = "m7g.large"
}

variable "ami_id" {
  description = "AMI to boot, or null for the latest Amazon Linux 2023 of the instance's architecture. A newer AMI does not replace a running node."
  type        = string
  default     = null
}

variable "root_volume_size_gib" {
  description = "Size of the root volume. The server's data is on the data volume, not here."
  type        = number
  default     = 20
}

variable "data_volume" {
  description = <<-EOT
    The EBS volume of the node's data (/var/lib/ratchet). It outlives the instance. Each data
    group reserves txlog_file_bytes (256MB by default) on every node, and the server syncs often,
    so size the IOPS and throughput for the write load.
  EOT
  type = object({
    size_gib    = optional(number, 100)
    type        = optional(string, "gp3")
    iops        = optional(number, 3000)
    throughput  = optional(number, 125)
    kms_key_arn = optional(string)
  })
  default  = {}
  nullable = false
}

variable "restore_snapshot_id" {
  description = <<-EOT
    Snapshot of a data volume to restore, such as one from the backup module. Setting it replaces
    the data volume with one made from the snapshot, and the instance with it. The old volume is
    deleted after its final snapshot, so final_snapshot must be on. Once applied, it can be dropped:
    that changes nothing. Restore a standalone node only: a clustered node restored from an older
    copy can lose committed entries (see the backup module).
  EOT
  type        = string
  default     = null

  validation {
    condition     = var.restore_snapshot_id == null || can(regex("^snap-[0-9a-f]{8,17}$", coalesce(var.restore_snapshot_id, "-")))
    error_message = "restore_snapshot_id must be a snapshot id: snap- and 8 or 17 hex digits."
  }

  # The server does not notice a copy rolled back in time: see ratchet-server issue 138.
  validation {
    condition     = var.restore_snapshot_id == null || var.role == "standalone"
    error_message = "restore_snapshot_id is for a standalone node only. Repair a clustered node with rr_cluster drop-node, a wiped data volume and add-node: see the backup module's README."
  }

  # The restore deletes the volume it replaces: its final snapshot is the only copy of today's data.
  validation {
    condition     = var.restore_snapshot_id == null || var.final_snapshot
    error_message = "restore_snapshot_id deletes the current data volume: turn final_snapshot on, so that a snapshot keeps it."
  }
}

variable "final_snapshot" {
  description = "Take a snapshot of the data volume when it is destroyed."
  type        = bool
  default     = true
}

variable "secret_arns" {
  description = "The node's secrets from the pki module: its cert, key and kek (node_secret_arns), and the nodes and clients CA certificates (ca_cert_secret_arns)."
  type = object({
    cert            = string
    key             = string
    kek             = string
    nodes_ca_cert   = string
    clients_ca_cert = string
  })
}

variable "monitor_secret_arns" {
  description = "Cert and key of the monitor client (pki client_secret_arns), for the ratchet-health command on the node. null leaves it out."
  type = object({
    cert = string
    key  = string
  })
  default = null
}

variable "monitoring" {
  description = <<-EOT
    The node's part of the monitoring module, or null for none. log_group and log_stream: Docker's
    awslogs driver writes the server log there, and `journalctl -u ratchet` keeps showing it.
    metric_namespace: a timer publishes CertificateDaysLeft there every 15 minutes, the days left
    on the certificate the server presents, or on the node CA or client CA if one ends sooner.
    policy_json: the monitoring module's node_policy_json for this node. Turning it on or off, or a
    new log group, stream or namespace, replaces the instance; a new policy does not.
  EOT
  type = object({
    log_group        = string
    log_stream       = string
    metric_namespace = string
    policy_json      = string
  })
  default = null

  # They go into the unit's ExecStart line and the timer's script, unquoted by the shell.
  validation {
    condition = var.monitoring == null || (
      can(regex("^/[A-Za-z0-9_./-]+$", try(var.monitoring.log_group, ""))) &&
      can(regex("^[A-Za-z0-9_.-]+$", try(var.monitoring.log_stream, ""))) &&
      can(regex("^[A-Za-z0-9_./-]+$", try(var.monitoring.metric_namespace, "")))
    )
    error_message = "monitoring needs a log_group that starts with /, and a log_stream and metric_namespace of letters, digits, '_', '.', '-' (and '/' in the namespace)."
  }
}

variable "node_policy_json" {
  description = "IAM policy that lets the node read its secrets: the pki module's node_policy_json for this node."
  type        = string
}

variable "admin_principal" {
  description = "SPIFFE ID that may create topics and set ACLs while no ACL rule exists (admin_principal in rr.conf). Empty: nobody."
  type        = string
  default     = ""

  validation {
    condition     = var.admin_principal == "" || can(regex("^spiffe://[^/]+/.+", var.admin_principal))
    error_message = "admin_principal must be empty or a SPIFFE ID with a path."
  }
}

variable "log_level" {
  description = "Server log level: trace, debug, info, warn or error. The log is JSON on the journal: journalctl -u ratchet."
  type        = string
  default     = "info"

  validation {
    condition     = contains(["trace", "debug", "info", "warn", "error"], var.log_level)
    error_message = "log_level must be trace, debug, info, warn or error."
  }
}

variable "settings" {
  description = <<-EOT
    More rr.conf settings, by section, for example { storage = { txlog_file_bytes = "512MB" } }.
    The settings that this module writes (listener, TLS files, KEK, role, zone, admin principal,
    extension path, log format and file) cannot be set here: use the module's variables.
  EOT
  type        = map(map(string))
  default     = {}

  validation {
    condition = alltrue(flatten([
      for s, kv in var.settings : concat(
        [can(regex("^[a-z_]+(\\.[a-z0-9_]+)?$", s))],
        [for k, v in kv : can(regex("^[a-z_]+$", k)) && !strcontains(v, "\n")],
      )
    ]))
    error_message = "Sections are lowercase names (ext.<name> for an extension), keys are lowercase names, and values hold no newline."
  }

  validation {
    condition = !anytrue(flatten([
      for s, kv in var.settings : [
        for k in keys(kv) : contains(lookup({
          server     = ["server_role", "zone", "listen_addr", "listen_port", "tls_cert", "tls_key", "tls_ca", "peer_tls_ca", "pid_file"]
          security   = ["file_encryption_enabled", "kek_path", "admin_principal"]
          extensions = ["extension_path"]
          logging    = ["level", "format", "file"]
        }, s, []), k)
      ]
    ]))
    error_message = "settings cannot override a setting that the module writes."
  }
}

variable "enable_ssm" {
  description = "Attach AmazonSSMManagedInstanceCore, for Session Manager instead of SSH and for running ratchet-health remotely."
  type        = bool
  default     = true
}

variable "tags" {
  description = "Tags for every resource."
  type        = map(string)
  default     = {}
}
