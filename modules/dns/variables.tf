variable "zone_name" {
  description = "Name of the private hosted zone that holds the node names, for example mq.internal. Each node is `<node name>.<zone_name>`."
  type        = string

  validation {
    condition     = can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)*[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", var.zone_name)) && length(var.zone_name) <= 189
    error_message = "zone_name must be a lowercase DNS name without a trailing dot, at most 189 bytes so a node name fits in 253."
  }
}

variable "create_zone" {
  description = "Make the private hosted zone. false uses the existing zone in zone_id."
  type        = bool
  default     = true
}

variable "zone_id" {
  description = "ID of an existing private hosted zone named zone_name, when create_zone is false."
  type        = string
  default     = null

  validation {
    condition     = var.create_zone == (var.zone_id == null)
    error_message = "Give zone_id exactly when create_zone is false."
  }
}

variable "vpc_ids" {
  description = "VPCs to associate with a zone that this module makes. At least one when create_zone is true. Clients in other VPCs need their VPC here, or an association of their own."
  type        = list(string)
  default     = []

  validation {
    condition     = !var.create_zone || length(var.vpc_ids) > 0
    error_message = "Give at least one VPC in vpc_ids when create_zone is true."
  }
}

variable "node_names" {
  description = <<-EOT
    Names of the nodes. Each gets the name `<node name>.<zone_name>`, which is part of its
    identity: never rename a node that keeps its data.
  EOT
  type        = list(string)

  validation {
    condition     = alltrue([for n in var.node_names : can(regex("^[a-z0-9][a-z0-9-]{0,62}$", n))])
    error_message = "Each node name must be 1 to 63 lowercase letters, digits or '-'."
  }
}

variable "records" {
  description = <<-EOT
    A records to make: node name to its IP addresses. Leave a node out when something else owns
    its record, for example external-dns on EKS.
  EOT
  type        = map(list(string))
  default     = {}

  validation {
    condition     = alltrue([for n in keys(var.records) : contains(var.node_names, n)])
    error_message = "Each key of records must be one of node_names."
  }
}

variable "ttl" {
  description = "TTL of the node records, in seconds. Short, so that a replaced instance is found again soon."
  type        = number
  default     = 30
}

variable "tags" {
  description = "Tags for the zone."
  type        = map(string)
  default     = {}
}
