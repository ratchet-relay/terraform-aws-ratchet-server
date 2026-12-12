variable "region" {
  description = "AWS region."
  type        = string
  default     = "us-east-1"
}

variable "vpc_id" {
  description = "VPC of the node."
  type        = string
}

variable "subnet_id" {
  description = "Private subnet of the node. It needs a way out to ghcr.io and the AWS APIs (a NAT gateway or endpoints)."
  type        = string
}

variable "client_cidr_blocks" {
  description = "Networks of the clients."
  type        = list(string)
}

variable "image" {
  description = "Server image."
  type        = string
  default     = "ghcr.io/ratchet-relay/ratchet-server:v0.1.0"
}
