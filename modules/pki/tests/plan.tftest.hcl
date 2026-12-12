# Plan-only tests. They need no AWS account: on a first plan every secret is new, so the module
# reads nothing from Secrets Manager, and the provider is told to make no other call. Mock
# providers cannot be used here, because they do not support ephemeral resources. A brought CA
# is read at plan time, so it is tested in tests/integration against moto instead.

provider "aws" {
  region                      = "us-east-1"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
}

# Who runs Terraform: the role behind the session is the one the CA key policy lets in.
override_data {
  target = data.aws_caller_identity.current
  values = {
    account_id = "123456789012"
    arn        = "arn:aws:sts::123456789012:assumed-role/terraform/ci"
  }
}

override_data {
  target = data.aws_iam_session_context.current
  values = {
    issuer_arn = "arn:aws:iam::123456789012:role/terraform"
  }
}

variables {
  name         = "orders"
  trust_domain = "example.org"
  nodes = {
    ratchet-0 = "ratchet-0.mq.internal"
    ratchet-1 = "ratchet-1.mq.internal"
  }
  clients = {
    admin   = "spiffe://example.org/rr/admin"
    monitor = "spiffe://example.org/rr/monitor"
  }
  node_readable_clients = ["monitor"]
  node_ca               = { generate = true }
  client_ca             = { generate = true }
}

run "node_ids_name_host_and_port" {
  command = plan

  assert {
    condition = output.node_ids == {
      ratchet-0 = "spiffe://example.org/node/ratchet-0.mq.internal:7443"
      ratchet-1 = "spiffe://example.org/node/ratchet-1.mq.internal:7443"
    }
    error_message = "node_ids must be spiffe://<trust_domain>/node/<host>:<port>."
  }
}

run "port_is_part_of_the_identity" {
  command = plan

  variables {
    port = 9443
  }

  assert {
    condition     = output.node_ids["ratchet-0"] == "spiffe://example.org/node/ratchet-0.mq.internal:9443"
    error_message = "node_ids must carry the port."
  }
}

run "secrets_follow_the_layout" {
  command = plan

  assert {
    condition = alltrue([
      aws_secretsmanager_secret.leaf_key["node/ratchet-0"].name == "ratchet/orders/node/ratchet-0/key",
      aws_secretsmanager_secret.leaf_cert["node/ratchet-0"].name == "ratchet/orders/node/ratchet-0/cert",
      aws_secretsmanager_secret.kek["ratchet-0"].name == "ratchet/orders/node/ratchet-0/kek",
      aws_secretsmanager_secret.leaf_key["client/admin"].name == "ratchet/orders/client/admin/key",
      aws_secretsmanager_secret.ca_cert["nodes"].name == "ratchet/orders/ca/nodes/cert",
      aws_secretsmanager_secret.ca_key["clients"].name == "ratchet/orders/ca/clients/key",
    ])
    error_message = "Secret names must follow ratchet/<name>/... as the README documents."
  }

  assert {
    condition     = length(aws_secretsmanager_secret.kek) == 2 && length(aws_secretsmanager_secret.leaf_key) == 4
    error_message = "Each node needs a KEK; each node and client needs a key."
  }
}

run "expiry_covers_every_certificate" {
  # The dates are known only once the certificates are signed: the integration tests check them.
  command = plan

  assert {
    condition = toset(keys(output.certificate_expiry)) == toset([
      "ca/nodes", "ca/clients", "node/ratchet-0", "node/ratchet-1", "client/admin", "client/monitor",
    ])
    error_message = "certificate_expiry must name every certificate by its secret path."
  }

  assert {
    condition     = toset(keys(output.node_certificate_expiry)) == toset(["ratchet-0", "ratchet-1"])
    error_message = "node_certificate_expiry must name every node."
  }
}

run "kek_and_keys_are_write_only" {
  command = plan

  assert {
    condition = alltrue(concat(
      [for v in aws_secretsmanager_secret_version.kek : v.secret_string == null],
      [for v in aws_secretsmanager_secret_version.leaf_key : v.secret_string == null],
      [for v in aws_secretsmanager_secret_version.ca_key : v.secret_string == null],
    ))
    error_message = "Keys and KEKs must go through secret_string_wo, never secret_string."
  }
}

run "cas_have_the_right_path_length" {
  command = plan

  assert {
    condition     = tls_self_signed_cert.ca["clients"].max_path_length == 1 && tls_self_signed_cert.ca["nodes"].max_path_length == 0
    error_message = "The client CA allows one intermediate; the node CA asks for none."
  }
}

run "only_the_terraform_identity_and_readers_get_a_ca_key" {
  command = plan

  variables {
    ca_key_readers = ["arn:aws:iam::123456789012:role/ci-plan"]
  }

  assert {
    condition     = output.ca_key_readers == tolist(["arn:aws:iam::123456789012:role/terraform", "arn:aws:iam::123456789012:role/ci-plan"])
    error_message = "The readers must be the role that runs Terraform, then ca_key_readers."
  }

  assert {
    condition     = keys(aws_secretsmanager_secret_policy.ca_key) == ["clients", "nodes"]
    error_message = "Each generated CA key secret needs its resource policy."
  }

  assert {
    condition = alltrue([
      for k in ["nodes", "clients"] : (
        jsondecode(data.aws_iam_policy_document.ca_key[k].json).Statement[0].Effect == "Deny" &&
        toset(jsondecode(data.aws_iam_policy_document.ca_key[k].json).Statement[0].Action) == toset([
          "secretsmanager:GetSecretValue",
          "secretsmanager:PutSecretValue",
          "secretsmanager:UpdateSecret",
        ]) &&
        jsondecode(data.aws_iam_policy_document.ca_key[k].json).Statement[0].Principal == "*" &&
        toset(jsondecode(data.aws_iam_policy_document.ca_key[k].json).Statement[0].Condition.ArnNotLike["aws:PrincipalArn"]) == toset(output.ca_key_readers)
      )
    ])
    error_message = "The CA key policy must deny reading and replacing the key to every principal but the readers."
  }
}

run "the_policy_never_denies_changing_itself" {
  command = plan

  assert {
    condition = alltrue([
      for k in ["nodes", "clients"] : !anytrue([
        for a in jsondecode(data.aws_iam_policy_document.ca_key[k].json).Statement[0].Action :
        contains(["secretsmanager:PutResourcePolicy", "secretsmanager:DeleteResourcePolicy", "secretsmanager:*"], a)
      ])
    ])
    error_message = "Denying policy changes would lock every admin out of the secret."
  }
}

run "refuses_a_ca_that_is_both_made_and_brought" {
  command = plan

  variables {
    node_ca = {
      generate       = true
      cert_pem       = "-----BEGIN CERTIFICATE-----\n"
      key_secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:byo-AbCdEf"
    }
  }

  expect_failures = [var.node_ca]
}

run "refuses_a_ca_that_is_neither" {
  command = plan

  variables {
    client_ca = {}
  }

  expect_failures = [var.client_ca]
}

run "refuses_a_brought_ca_without_its_key" {
  command = plan

  variables {
    node_ca = { cert_pem = "-----BEGIN CERTIFICATE-----\n" }
  }

  expect_failures = [var.node_ca]
}

run "refuses_a_reader_that_is_not_an_iam_arn" {
  command = plan

  variables {
    ca_key_readers = ["arn:aws:sts::123456789012:assumed-role/terraform/ci"]
  }

  expect_failures = [var.ca_key_readers]
}

run "an_existing_kms_key_is_used" {
  command = plan

  variables {
    create_kms_key = false
    kms_key_arn    = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000000"
  }

  assert {
    condition     = length(aws_kms_key.this) == 0 && output.kms_key_arn == "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000000"
    error_message = "With create_kms_key = false, the given key is used and none is made."
  }
}

run "refuses_a_bad_trust_domain" {
  command = plan

  variables {
    trust_domain = "example.org/path"
  }

  expect_failures = [var.trust_domain]
}

run "refuses_a_bad_host" {
  command = plan

  variables {
    nodes = { ratchet-0 = "0.0.0.0" }
  }

  expect_failures = [var.nodes]
}

run "refuses_a_client_under_node" {
  command = plan

  variables {
    clients               = { sneaky = "spiffe://example.org/node/ratchet-9.mq.internal:7443" }
    node_readable_clients = []
  }

  expect_failures = [var.clients]
}

run "refuses_an_unknown_readable_client" {
  command = plan

  variables {
    node_readable_clients = ["nobody"]
  }

  expect_failures = [var.node_readable_clients]
}

run "refuses_a_kms_arn_while_creating_a_key" {
  command = plan

  variables {
    kms_key_arn = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000000"
  }

  expect_failures = [var.kms_key_arn]
}

run "refuses_a_short_recovery_window" {
  command = plan

  variables {
    recovery_window_in_days = 3
  }

  expect_failures = [var.recovery_window_in_days]
}
