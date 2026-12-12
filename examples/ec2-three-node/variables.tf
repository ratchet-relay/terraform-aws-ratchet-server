variable "region" {
  description = "AWS region."
  type        = string
  default     = "us-east-1"
}

variable "vpc_id" {
  description = "VPC of the nodes."
  type        = string
}

variable "subnet_ids" {
  description = "Three private subnets in three availability zones, one per node. They need a way out to ghcr.io and the AWS APIs."
  type        = list(string)

  validation {
    condition     = length(var.subnet_ids) == 3
    error_message = "Give three subnets."
  }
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

variable "node_ca_cert_file" {
  description = "PEM file of your node CA (pathlen:0)."
  type        = string
}

variable "node_ca_key_secret_arn" {
  description = "Secret holding the node CA's PEM key."
  type        = string
}

variable "client_ca_cert_file" {
  description = "PEM file of your client CA."
  type        = string
}

variable "client_ca_key_secret_arn" {
  description = "Secret holding the client CA's PEM key."
  type        = string
}
