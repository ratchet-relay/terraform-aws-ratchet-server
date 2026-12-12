variable "name" {
  description = "Name of the cluster: the security group is ratchet-<name>-node."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{0,31}$", var.name))
    error_message = "name must be 1 to 32 lowercase letters, digits or '-', starting with a letter or digit."
  }
}

variable "vpc_id" {
  description = "VPC of the nodes."
  type        = string
}

variable "port" {
  description = "Port of the node listener (listen_port). Peers and clients both use it."
  type        = number
  default     = 7443

  validation {
    condition     = var.port >= 1 && var.port <= 65535 && floor(var.port) == var.port
    error_message = "port must be 1 to 65535."
  }
}

variable "client_cidr_blocks" {
  description = "IPv4 CIDR blocks of the clients that may reach the nodes. A client that a node redirects must reach every node, not only one."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for c in var.client_cidr_blocks : can(cidrhost(c, 0)) && !strcontains(c, ":")])
    error_message = "Each client CIDR block must be an IPv4 CIDR block."
  }

  validation {
    condition     = !contains(var.client_cidr_blocks, "0.0.0.0/0")
    error_message = "0.0.0.0/0 would open the nodes to the internet. Name the client networks."
  }
}

variable "client_security_group_ids" {
  description = "Security groups of the clients that may reach the nodes."
  type        = list(string)
  default     = []
}

variable "egress_cidr_blocks" {
  description = <<-EOT
    Where the nodes may connect: other nodes, ghcr.io for the server image, and the AWS APIs
    (Secrets Manager, SSM). The default allows any address; narrow it when the VPC reaches those
    through endpoints and a proxy.
  EOT
  type        = list(string)
  default     = ["0.0.0.0/0"]

  validation {
    condition     = alltrue([for c in var.egress_cidr_blocks : can(cidrhost(c, 0)) && !strcontains(c, ":")])
    error_message = "Each egress CIDR block must be an IPv4 CIDR block."
  }
}

variable "tags" {
  description = "Tags for every resource."
  type        = map(string)
  default     = {}
}
