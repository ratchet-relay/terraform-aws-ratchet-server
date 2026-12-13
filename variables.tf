# ---------------------------------------------------------------------------------------------
# The cluster

variable "name" {
  description = "Name of the cluster. It prefixes the secrets (`ratchet/<name>`), the KMS alias and the security group."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{0,31}$", var.name))
    error_message = "name must be 1 to 32 lowercase letters, digits or '-', starting with a letter or digit."
  }
}

variable "nodes" {
  description = <<-EOT
    The nodes, by name. The name is the node's host in the zone: `<name>.<zone_name>`. One node
    with role standalone, or 3 to 16 clustered nodes plus any read replicas. Spread the clustered
    nodes over availability zones: each subnet's zone is the node's zone in rr.conf. private_ip
    fixes the node's address; by default it takes one from the subnet, and keeps it across
    instance replacements either way. server_version overrides the cluster's version for one
    node, to roll an upgrade one node at a time. monitoring = false keeps one node from shipping
    its log and publishing its certificate metric while monitoring is on, to turn it on one node
    at a time: each change replaces the node's instance. restore_snapshot_id restores a
    standalone node's data volume from a snapshot: see the README.
  EOT
  type = map(object({
    subnet_id      = string
    role           = optional(string, "clustered")
    private_ip     = optional(string)
    instance_type  = optional(string)
    server_version = optional(string)
    monitoring     = optional(bool, true)

    restore_snapshot_id = optional(string)
  }))

  validation {
    condition     = alltrue([for n in values(var.nodes) : n.restore_snapshot_id == null || n.role == "standalone"])
    error_message = "restore_snapshot_id is for a standalone node only: a clustered node restored from an older copy can lose committed entries (ratchet-server issue 138). Repair a clustered node with drop-node, a wiped data volume and add-node: see the README."
  }

  validation {
    condition     = alltrue([for n in values(var.nodes) : n.restore_snapshot_id == null]) || var.final_snapshot
    error_message = "restore_snapshot_id deletes the node's current data volume: turn final_snapshot on, so that a snapshot keeps it."
  }

  validation {
    condition     = alltrue([for n in values(var.nodes) : n.server_version == null || can(regex(local.version_pattern, coalesce(n.server_version, "-")))])
    error_message = "A node's server_version must be a release version, such as 0.2.0 or v0.2.0-rc.1."
  }

  validation {
    condition     = alltrue([for k, n in var.nodes : contains(["standalone", "clustered", "read_replica"], n.role)])
    error_message = "A node's role must be standalone, clustered or read_replica."
  }

  validation {
    condition = (
      length(var.nodes) == 1 && alltrue([for n in values(var.nodes) : n.role == "standalone"])
      ) || (
      !anytrue([for n in values(var.nodes) : n.role == "standalone"]) &&
      length([for n in values(var.nodes) : n if n.role == "clustered"]) >= 3 &&
      length([for n in values(var.nodes) : n if n.role == "clustered"]) <= 16
    )
    error_message = "Give one standalone node, or 3 to 16 clustered nodes and any read replicas."
  }
}

variable "vpc_id" {
  description = "VPC of the nodes. The private hosted zone is associated with it."
  type        = string
}

variable "port" {
  description = "Port of every node (listen_port). Peers and clients both use it."
  type        = number
  default     = 7443
}

variable "server_version" {
  description = <<-EOT
    Version of Ratchet Relay Server to run, such as 0.1.0 or v0.1.0-rc.1: a release tag, with or
    without its v. Every node runs `<image_repository>:v<version>`. A change replaces every
    instance that names no version of its own: see the README before an upgrade.
  EOT
  type        = string

  validation {
    condition     = can(regex(local.version_pattern, var.server_version))
    error_message = "server_version must be a release version, such as 0.1.0 or v0.1.0-rc.1."
  }
}

variable "image_repository" {
  description = "Where the nodes pull the server image from: the release repository, or a mirror of it such as an ECR pull-through cache. Its tags must be the release tags."
  type        = string
  default     = "ghcr.io/ratchet-relay/ratchet-server"

  validation {
    condition     = can(regex("^[a-z0-9.-]+(:[0-9]+)?/[a-z0-9._/-]+$", var.image_repository))
    error_message = "image_repository must be a registry and a repository, without a tag."
  }
}

# ---------------------------------------------------------------------------------------------
# DNS

variable "zone_name" {
  description = "Private hosted zone of the node names, for example ratchet.internal."
  type        = string
}

variable "create_zone" {
  description = "Create the private hosted zone. false uses zone_id."
  type        = bool
  default     = true
}

variable "zone_id" {
  description = "Existing private hosted zone named zone_name, when create_zone is false."
  type        = string
  default     = null
}

# ---------------------------------------------------------------------------------------------
# Identities

variable "trust_domain" {
  description = "SPIFFE trust domain of the cluster: node IDs are `spiffe://<trust_domain>/node/<host>:<port>`."
  type        = string
}

variable "clients" {
  description = "Client certificates to issue, by name: name => SPIFFE ID. The IDs need ACL rules on the cluster, except the admin client while no rule exists."
  type        = map(string)
  default     = {}
}

variable "admin_client" {
  description = "Name of a client in clients that may create topics and set ACLs while no ACL rule exists (admin_principal), and that founds the cluster. null: none."
  type        = string
  default     = null

  validation {
    condition     = var.admin_client == null || contains(keys(var.clients), coalesce(var.admin_client, "-"))
    error_message = "admin_client must name a client in clients."
  }
}

variable "monitor_client" {
  description = "Name of a client in clients whose cert and key each node holds, for the ratchet-health command. It needs an ACL rule with monitor on \"*\". null: none."
  type        = string
  default     = null

  validation {
    condition     = var.monitor_client == null || contains(keys(var.clients), coalesce(var.monitor_client, "-"))
    error_message = "monitor_client must name a client in clients."
  }
}

variable "node_ca" {
  description = "The CA of the node certificates: { generate = true }; { cert_pem, key_secret_arn } of your own; or { cert_pem, offline = true }, which keeps the CA key out of AWS and signs through signed_certificates. See the pki module."
  type = object({
    generate       = optional(bool, false)
    cert_pem       = optional(string)
    key_secret_arn = optional(string)
    offline        = optional(bool, false)
  })
  nullable = false
}

variable "client_ca" {
  description = "The CA of the client certificates, as node_ca."
  type = object({
    generate       = optional(bool, false)
    cert_pem       = optional(string)
    key_secret_arn = optional(string)
    offline        = optional(bool, false)
  })
  nullable = false
}

variable "signed_certificates" {
  description = "Under an offline CA: the certificates you signed from certificate_requests, as PEM by path (node/<name>, client/<name>). See the pki module."
  type        = map(string)
  default     = {}
  nullable    = false
}

variable "ca_key_readers" {
  description = "IAM roles and users, besides the caller, that may read a generated CA key."
  type        = list(string)
  default     = []
}

variable "create_kms_key" {
  description = "Create the KMS key of the secrets. false uses kms_key_arn."
  type        = bool
  default     = true
}

variable "kms_key_arn" {
  description = "KMS key of the secrets, when create_kms_key is false."
  type        = string
  default     = null
}

variable "recovery_window_in_days" {
  description = "Recovery window of a deleted secret: 0, or 7 to 30."
  type        = number
  default     = 30
}

# ---------------------------------------------------------------------------------------------
# Instances

variable "instance_type" {
  description = "Instance type of every node that names none. arm64 and x86_64 both work."
  type        = string
  default     = "m7g.large"
}

variable "ami_id" {
  description = "AMI of the nodes, or null for the latest Amazon Linux 2023 of each instance's architecture."
  type        = string
  default     = null
}

variable "data_volume" {
  description = "The EBS data volume of each node: { size_gib, type, iops, throughput, kms_key_arn }. See the ec2_node module."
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

variable "final_snapshot" {
  description = "Take a snapshot of each data volume when it is destroyed."
  type        = bool
  default     = true
}

variable "enable_ssm" {
  description = "Let the nodes use Session Manager: no SSH, and ratchet-health runs through SSM."
  type        = bool
  default     = true
}

variable "settings" {
  description = "More rr.conf settings for every node, by section. See the ec2_node module."
  type        = map(map(string))
  default     = {}
}

variable "log_level" {
  description = "Server log level: trace, debug, info, warn or error."
  type        = string
  default     = "info"
}

# ---------------------------------------------------------------------------------------------
# Monitoring

variable "monitoring" {
  description = <<-EOT
    The monitoring module, or null for none: the server log in the log group `/ratchet/<name>`,
    alarms on each node's status checks and certificates, and an SNS topic. { log_retention_days,
    alarm_topic_arn, kms_key_arn, certificate_days_left }: see modules/monitoring. Turning it on
    replaces every instance in one apply, as a new server_version does; to roll it, see the
    README.
  EOT
  type = object({
    log_retention_days    = optional(number, 90)
    alarm_topic_arn       = optional(string)
    kms_key_arn           = optional(string)
    certificate_days_left = optional(number, 30)
  })
  default = null
}

# ---------------------------------------------------------------------------------------------
# Backup

variable "backup" {
  description = <<-EOT
    Scheduled snapshots of every node's data volume, or null for none. { schedule, retain_count,
    cross_region_copy }: see modules/backup. By default a snapshot a day at 03:00 UTC, 14 kept.
    Only a standalone node may be restored from one: see the README.
  EOT
  type = object({
    schedule = optional(object({
      interval_hours  = optional(number, 24)
      start_time      = optional(string, "03:00")
      cron_expression = optional(string)
    }), {})
    retain_count = optional(number, 14)
    cross_region_copy = optional(object({
      region      = string
      retain_days = optional(number, 14)
      kms_key_arn = optional(string)
    }))
  })
  default = null
}

# ---------------------------------------------------------------------------------------------
# Network

variable "client_cidr_blocks" {
  description = "IPv4 CIDR blocks of the clients. Each client must reach every node."
  type        = list(string)
  default     = []
}

variable "client_security_group_ids" {
  description = "Security groups of the clients."
  type        = list(string)
  default     = []
}

variable "egress_cidr_blocks" {
  description = "Where the nodes may connect: peers, ghcr.io and the AWS APIs."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "tags" {
  description = "Tags for every resource."
  type        = map(string)
  default     = {}
}
