variable "name" {
  description = "Name of the cluster. The policy snapshots the volumes tagged `ratchet:cluster = <name>` and `ratchet:volume = data`, which ec2_node puts on each data volume."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{0,31}$", var.name))
    error_message = "name must be 1 to 32 lowercase letters, digits or '-', starting with a letter or digit."
  }
}

variable "schedule" {
  description = <<-EOT
    When to snapshot: every interval_hours (1, 2, 3, 4, 6, 8, 12 or 24), starting at start_time
    (HH:MM, UTC); or cron_expression, such as "cron(0 3 ? * SUN *)", instead of both. DLM starts
    a snapshot within an hour of the time.
  EOT
  type = object({
    interval_hours  = optional(number, 24)
    start_time      = optional(string, "03:00")
    cron_expression = optional(string)
  })
  default  = {}
  nullable = false

  validation {
    condition     = contains([1, 2, 3, 4, 6, 8, 12, 24], var.schedule.interval_hours)
    error_message = "schedule.interval_hours must be 1, 2, 3, 4, 6, 8, 12 or 24."
  }

  validation {
    condition     = can(regex("^([01][0-9]|2[0-3]):[0-5][0-9]$", var.schedule.start_time))
    error_message = "schedule.start_time must be HH:MM, in UTC."
  }

  validation {
    condition     = var.schedule.cron_expression == null || can(regex("^cron\\(.+\\)$", coalesce(var.schedule.cron_expression, "-")))
    error_message = "schedule.cron_expression must be cron(...), as DLM writes it."
  }
}

variable "retain_count" {
  description = "Snapshots to keep of each volume: the oldest goes when a new one is made. 1 to 1000."
  type        = number
  default     = 14

  validation {
    condition     = var.retain_count >= 1 && var.retain_count <= 1000 && floor(var.retain_count) == var.retain_count
    error_message = "retain_count must be a whole number from 1 to 1000."
  }
}

variable "cross_region_copy" {
  description = <<-EOT
    Copy each snapshot to another region, kept retain_days. kms_key_arn is a key in that region
    to encrypt the copies with; null uses that region's default EBS key. null: no copy.
  EOT
  type = object({
    region      = string
    retain_days = optional(number, 14)
    kms_key_arn = optional(string)
  })
  default = null

  validation {
    condition     = var.cross_region_copy == null || can(regex("^[a-z]{2}(-[a-z]+)+-[0-9]$", try(var.cross_region_copy.region, "")))
    error_message = "cross_region_copy.region must be a region, such as us-west-2."
  }

  validation {
    condition     = var.cross_region_copy == null || try(var.cross_region_copy.retain_days >= 1, false)
    error_message = "cross_region_copy.retain_days must be at least 1."
  }
}

variable "kms_key_arns" {
  description = "Customer managed KMS keys that the snapshots use: the data volumes' key (data_volume.kms_key_arn), if not the default EBS key, and cross_region_copy.kms_key_arn. The policy's role gets the rights DLM needs on them; each key's policy must let the account's IAM policies grant them."
  type        = list(string)
  default     = []
  nullable    = false
}

variable "tags" {
  description = "Tags for every resource."
  type        = map(string)
  default     = {}
}
