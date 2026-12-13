variable "name" {
  description = "Name of the cluster. It names the log group (`/ratchet/<name>`), the topic, the KMS alias and the alarms."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{0,31}$", var.name))
    error_message = "name must be 1 to 32 lowercase letters, digits or '-', starting with a letter or digit."
  }
}

variable "nodes" {
  description = "The nodes, by name: { instance_id }, for their status check alarms."
  type = map(object({
    instance_id = string
  }))
}

variable "reporting_nodes" {
  description = <<-EOT
    Names of the nodes that ship their log and publish their certificate's days left: each gets a
    log stream, an IAM policy (node_policy_json) and a certificate alarm. Give names known at plan,
    never taken from the nodes' outputs, so the streams can exist before the instances. Each
    should be in nodes, though this cannot be checked here: a check would tie the streams to the
    instances.
  EOT
  type        = set(string)
  default     = []
  nullable    = false

  validation {
    condition     = alltrue([for n in var.reporting_nodes : can(regex("^[a-z0-9][a-z0-9-]{0,62}$", n))])
    error_message = "Each of reporting_nodes must be a node name: 1 to 63 lowercase letters, digits or '-'."
  }
}

variable "log_retention_days" {
  description = "Days to keep the server log in CloudWatch Logs: one of the values CloudWatch allows, or 0 to keep it forever."
  type        = number
  default     = 90

  validation {
    condition     = contains([0, 1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653], var.log_retention_days)
    error_message = "log_retention_days must be 0 or a retention that CloudWatch Logs allows, such as 30, 90 or 365."
  }
}

variable "alarm_topic_arn" {
  description = "SNS topic that every alarm notifies, when it goes into alarm and when it recovers. null makes one: `ratchet-<name>-alarms`, encrypted with the KMS key."
  type        = string
  default     = null
}

variable "kms_key_arn" {
  description = <<-EOT
    KMS key of the log group and of the topic made here. null makes one, `alias/ratchet-<name>-monitoring`,
    whose policy lets CloudWatch Logs use it for this log group and CloudWatch alarms publish to
    the topic. A key given here needs the same in its policy. It is a key of its own, not the
    key of the secrets: neither service needs a way to the secrets.
  EOT
  type        = string
  default     = null
}

variable "certificate_days_left" {
  description = <<-EOT
    Alarm when a reporting node's certificate, as the server presents it, or the node CA or the
    client CA it holds, has fewer days left than this. The default is the pki module's renewal
    window: from then on an apply renews (or certificates_to_sign lists) the certificate, and a
    restart serves the new one, which clears the alarm.
  EOT
  type        = number
  default     = 30

  validation {
    condition     = var.certificate_days_left > 0
    error_message = "certificate_days_left must be more than 0."
  }
}

variable "certificates_to_sign" {
  description = "The pki module's certificates_to_sign. A plan warns while it is not empty."
  type        = list(string)
  default     = []
  nullable    = false
}

variable "tags" {
  description = "Tags for every resource."
  type        = map(string)
  default     = {}
}
