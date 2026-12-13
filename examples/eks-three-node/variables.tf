variable "region" {
  description = "AWS region."
  type        = string
  default     = "us-east-1"
}

variable "cluster_name" {
  description = "The EKS cluster. It needs the eks-pod-identity-agent and aws-ebs-csi-driver add-ons, the Secrets Store CSI driver with its AWS provider, the AWS Load Balancer Controller, and external-dns."
  type        = string
}

variable "vpc_id" {
  description = "VPC of the EKS cluster, for the private zone."
  type        = string
}

variable "zones" {
  description = "Three availability zones of the cluster's worker nodes, one per Ratchet node."
  type        = list(string)

  validation {
    condition     = length(var.zones) == 3
    error_message = "Give three zones."
  }
}

variable "client_cidr_blocks" {
  description = "Networks of the clients, and of the cluster's pods, which dial each other through the NLBs."
  type        = list(string)
}

variable "data_volume_kms_key_arn" {
  description = "Customer managed KMS key for the data volumes. null: the default EBS key."
  type        = string
  default     = null
}

variable "ebs_csi_driver_role_name" {
  description = "The EBS CSI driver's IAM role, to give it the rights on data_volume_kms_key_arn."
  type        = string
  default     = null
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
