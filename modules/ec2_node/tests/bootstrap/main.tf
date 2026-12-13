# Renders the bootstrap with sample values, for shellcheck in CI:
#   terraform -chdir=modules/ec2_node/tests/bootstrap apply -auto-approve -var monitor=true -var monitoring=true
#   terraform -chdir=modules/ec2_node/tests/bootstrap output -raw script | shellcheck -

terraform {
  required_version = ">= 1.11"
}

variable "monitor" {
  description = "Render with a monitor client, which adds ratchet-health."
  type        = bool
  default     = false
}

variable "monitoring" {
  description = "Render with the monitoring module's part: the awslogs driver and the certificate metric timer."
  type        = bool
  default     = false
}

locals {
  arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/test"
}

output "script" {
  description = "The rendered bootstrap."
  value = templatefile("${path.module}/../../bootstrap.sh.tftpl", {
    region          = "us-east-1"
    image           = "ghcr.io/ratchet-relay/ratchet-server:v0.1.0"
    volume_serial   = "vol0123456789abcdef0"
    node_cert       = "${local.arn}/node/cert-AAAAAA"
    node_key        = "${local.arn}/node/key-BBBBBB"
    kek             = "${local.arn}/node/kek-CCCCCC"
    nodes_ca_cert   = "${local.arn}/ca/nodes/cert-DDDDDD"
    clients_ca_cert = "${local.arn}/ca/clients/cert-EEEEEE"
    monitor_cert    = var.monitor ? "${local.arn}/client/monitor/cert-FFFFFF" : ""
    monitor_key     = var.monitor ? "${local.arn}/client/monitor/key-GGGGGG" : ""
    port            = 7443
    rr_conf         = "[server]\nserver_role = clustered"
    log_driver      = var.monitoring ? "--log-driver awslogs --log-opt awslogs-region=us-east-1 --log-opt awslogs-group=/ratchet/test --log-opt awslogs-stream=ratchet-1 --log-opt awslogs-create-stream=false --log-opt mode=non-blocking --log-opt max-buffer-size=4m" : "--log-driver journald --log-opt tag=ratchet"
    metric          = var.monitoring ? "Ratchet" : ""
    cluster         = "test"
    node_name       = "ratchet-1"
    host            = "ratchet-1.mq.internal"
  })
}
