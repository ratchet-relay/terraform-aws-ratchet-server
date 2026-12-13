# Plan-only tests of the eks module: the roles' trust, the per-pod secret policy, external-dns's
# and the EBS CSI driver's rights, the storage class, the SecretProviderClasses and the chart's
# values. The real AWS provider with fake credentials, so that the policy documents are rendered
# as they will be; nothing here calls AWS. moto has no EKS Pod Identity associations (5.2.7), and
# no AWS mock enforces session-tag conditions, so no test applies the module.

provider "aws" {
  region                      = "us-east-1"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
}

variables {
  name         = "orders"
  cluster_name = "prod"

  nodes = {
    ratchet-0 = { host = "ratchet-0.ratchet.internal", zone = "us-east-1a" }
    ratchet-1 = { host = "ratchet-1.ratchet.internal", zone = "us-east-1b" }
    ratchet-2 = { host = "ratchet-2.ratchet.internal", zone = "us-east-1c" }
  }

  # What the pki module outputs for these nodes, with monitor in node_readable_clients.
  pki = {
    secret_name_prefix = "ratchet/orders"
    kms_key_arn        = "arn:aws:kms:us-east-1:123456789012:key/11111111-2222-3333-4444-555555555555"
    ca_cert_secret_arns = {
      nodes   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/orders/ca/nodes/cert-AAAAAA"
      clients = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/orders/ca/clients/cert-BBBBBB"
    }
    node_secret_arns = {
      for n in ["ratchet-0", "ratchet-1", "ratchet-2"] : n => {
        cert = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/orders/node/${n}/cert-CCCCCC"
        key  = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/orders/node/${n}/key-DDDDDD"
        kek  = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/orders/node/${n}/kek-EEEEEE"
      }
    }
    node_policy_json = {
      for n in ["ratchet-0", "ratchet-1", "ratchet-2"] : n => jsonencode({
        Version = "2012-10-17"
        Statement = [
          {
            Sid    = "ReadRatchetSecrets"
            Effect = "Allow"
            Action = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
            Resource = [
              "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/orders/node/${n}/cert-CCCCCC",
              "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/orders/node/${n}/key-DDDDDD",
              "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/orders/node/${n}/kek-EEEEEE",
              "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/orders/ca/nodes/cert-AAAAAA",
              "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/orders/ca/clients/cert-BBBBBB",
              "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/orders/client/monitor/cert-FFFFFF",
              "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/orders/client/monitor/key-GGGGGG",
            ]
          },
          {
            Sid       = "DecryptRatchetSecrets"
            Effect    = "Allow"
            Action    = "kms:Decrypt"
            Resource  = "arn:aws:kms:us-east-1:123456789012:key/11111111-2222-3333-4444-555555555555"
            Condition = { StringEquals = { "kms:ViaService" = "secretsmanager.us-east-1.amazonaws.com" } }
          },
        ]
      })
    }
  }
}

run "pod_identity_reads_only_the_pods_own_node" {
  command = plan

  assert {
    condition = (
      jsondecode(data.aws_iam_policy_document.trust["node"].json).Statement[0].Principal == { Service = "pods.eks.amazonaws.com" } &&
      toset(jsondecode(data.aws_iam_policy_document.trust["node"].json).Statement[0].Action) == toset(["sts:AssumeRole", "sts:TagSession"])
    )
    error_message = "Only EKS Pod Identity takes the pods' role, with session tags."
  }

  assert {
    condition = jsondecode(data.aws_iam_policy_document.trust["node"].json).Statement[0].Condition == {
      StringEquals = {
        "aws:RequestTag/eks-cluster-name"           = "prod"
        "aws:RequestTag/kubernetes-namespace"       = "ratchet"
        "aws:RequestTag/kubernetes-service-account" = "ratchet"
      }
    }
    error_message = "The role trusts only the chart's ServiceAccount, ratchet/ratchet, in cluster prod."
  }

  assert {
    condition = (
      aws_eks_pod_identity_association.this["node"].cluster_name == "prod" &&
      aws_eks_pod_identity_association.this["node"].namespace == "ratchet" &&
      aws_eks_pod_identity_association.this["node"].service_account == "ratchet" &&
      length(aws_eks_pod_identity_association.this) == 1
    )
    error_message = "One association, of the chart's ServiceAccount, and none for external-dns unless asked for."
  }

  assert {
    condition = [
      for s in jsondecode(data.aws_iam_policy_document.node[0].json).Statement : {
        resources = toset(flatten([s.Resource]))
        pod       = s.Condition.StringEquals["aws:PrincipalTag/kubernetes-pod-name"]
      } if startswith(s.Sid, "ReadOwnNode")
      ] == [
      for n in ["ratchet-0", "ratchet-1", "ratchet-2"] : {
        resources = toset(["arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/orders/node/${n}/*"])
        pod       = "ratchet-${n}-0"
      }
    ]
    error_message = "Each node's secrets path is readable only by its pod, ratchet-<node>-0, by the session tag kubernetes-pod-name."
  }

  # The path holds exactly the node's own three secrets, and no other node's: IAM's * spans '/',
  # so this checks the prefix as IAM matches it.
  assert {
    condition = alltrue(flatten([
      for n, own in local.node_own_arns : [
        for m, arns in local.node_own_arns : [
          for a in arns : startswith(a, trimsuffix(local.node_path_arns[n], "*")) == (m == n)
        ]
      ]
    ]))
    error_message = "A node's path covers its own certificate, key and KEK, and no other node's."
  }

  assert {
    condition = toset(flatten([
      for s in jsondecode(data.aws_iam_policy_document.node[0].json).Statement : s.Resource if s.Sid == "ReadShared"
      ])) == toset([
      "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/orders/ca/nodes/cert-AAAAAA",
      "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/orders/ca/clients/cert-BBBBBB",
      "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/orders/client/monitor/cert-FFFFFF",
      "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/orders/client/monitor/key-GGGGGG",
    ])
    error_message = "Every pod reads the CA certificates and the probe client, the rest of pki's node policy, and no node's key."
  }

  assert {
    condition = [
      for s in jsondecode(data.aws_iam_policy_document.node[0].json).Statement : s.Condition
      if s.Sid == "DecryptRatchetSecrets"
    ] == [{ StringEquals = { "kms:ViaService" = "secretsmanager.us-east-1.amazonaws.com" } }]
    error_message = "The pods decrypt with the secrets' key only through Secrets Manager."
  }

  assert {
    condition = local.storage_class == {
      name        = "ratchet-orders"
      provisioner = "ebs.csi.aws.com"
      parameters = {
        type               = "gp3"
        iops               = "3000"
        throughput         = "125"
        encrypted          = "true"
        tagSpecification_1 = "ratchet:cluster=orders"
        tagSpecification_2 = "ratchet:volume=data"
      }
    }
    error_message = "Encrypted gp3 volumes, tagged as the backup module's snapshot policy selects them."
  }

  assert {
    condition     = length(aws_iam_role.this) == 1 && length(aws_iam_role_policy.ebs_kms) == 0
    error_message = "No external-dns role or EBS key grant unless asked for."
  }

  assert {
    condition = [for d in split("---\n", output.secret_provider_classes) : yamldecode(d).metadata.name if d != ""] == [
      "ratchet-ca", "ratchet-ratchet-0-kek", "ratchet-ratchet-0-tls", "ratchet-ratchet-1-kek",
      "ratchet-ratchet-1-tls", "ratchet-ratchet-2-kek", "ratchet-ratchet-2-tls",
    ]
    error_message = "A SecretProviderClass for each node's TLS files, one for its KEK, and one for the CAs."
  }

  assert {
    condition = (
      local.secret_provider_classes["ratchet-ratchet-1-tls"].spec.parameters.usePodIdentity == "true" &&
      local.secret_provider_classes["ratchet-ratchet-1-tls"].spec.parameters.region == "us-east-1" &&
      local.secret_provider_classes["ratchet-ratchet-1-tls"].metadata.namespace == "ratchet" &&
      yamldecode(local.secret_provider_classes["ratchet-ratchet-1-tls"].spec.parameters.objects) == [
        { objectName = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/orders/node/ratchet-1/cert-CCCCCC", objectAlias = "tls.crt" },
        { objectName = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/orders/node/ratchet-1/key-DDDDDD", objectAlias = "tls.key" },
      ] &&
      yamldecode(local.secret_provider_classes["ratchet-ratchet-1-kek"].spec.parameters.objects) == [
        { objectName = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/orders/node/ratchet-1/kek-EEEEEE", objectAlias = "kek.bin" },
      ] &&
      yamldecode(local.secret_provider_classes["ratchet-ca"].spec.parameters.objects) == [
        { objectName = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/orders/ca/nodes/cert-AAAAAA", objectAlias = "nodes-ca.pem" },
        { objectName = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/orders/ca/clients/cert-BBBBBB", objectAlias = "clients-ca.pem" },
      ]
    )
    error_message = "The classes use Pod Identity and give the files the names the chart reads by default."
  }

  assert {
    condition = output.chart_values.nodes["ratchet-1"] == {
      host = "ratchet-1.ratchet.internal"
      role = "clustered"
      zone = "us-east-1b"
      tlsVolume = { csi = {
        driver           = "secrets-store.csi.k8s.io"
        readOnly         = true
        volumeAttributes = { secretProviderClass = "ratchet-ratchet-1-tls" }
      } }
      kekVolume = { csi = {
        driver           = "secrets-store.csi.k8s.io"
        readOnly         = true
        volumeAttributes = { secretProviderClass = "ratchet-ratchet-1-kek" }
      } }
      service = { annotations = { "external-dns.alpha.kubernetes.io/hostname" = "ratchet-1.ratchet.internal" } }
    }
    error_message = "Each node in the chart has its host, zone, CSI volumes and external-dns name."
  }

  assert {
    condition = (
      output.chart_values.fullnameOverride == "ratchet" &&
      output.chart_values.serviceAccount.create && length(output.chart_values.serviceAccount.annotations) == 0 &&
      output.chart_values.persistence == { size = "100Gi", storageClassName = "ratchet-orders" } &&
      output.chart_values.storageClass.create &&
      output.chart_values.tls.caVolume.csi.volumeAttributes.secretProviderClass == "ratchet-ca" &&
      output.chart_values.kek == { encoding = "base64" } &&
      output.chart_values.service.perNode.loadBalancerClass == "service.k8s.aws/nlb" &&
      output.chart_values.service.perNode.annotations["service.beta.kubernetes.io/aws-load-balancer-scheme"] == "internal" &&
      !contains(keys(output.chart_values), "adminPrincipal") &&
      !contains(keys(output.chart_values), "image")
    )
    error_message = "The chart gets the names the policy matches, the storage class, the CA volume, the base64 KEK as pki stores it, and internal NLBs, and nothing unset."
  }
}

run "irsa_reads_every_node" {
  command = plan

  variables {
    identity          = "irsa"
    oidc_provider_arn = "arn:aws:iam::123456789012:oidc-provider/oidc.eks.us-east-1.amazonaws.com/id/ABCDEF0123456789"
  }

  override_resource {
    target          = aws_iam_role.this["node"]
    override_during = plan
    values          = { arn = "arn:aws:iam::123456789012:role/ratchet-orders-pods" }
  }

  assert {
    condition = jsondecode(data.aws_iam_policy_document.trust["node"].json).Statement[0].Condition == {
      StringEquals = {
        "oidc.eks.us-east-1.amazonaws.com/id/ABCDEF0123456789:sub" = "system:serviceaccount:ratchet:ratchet"
        "oidc.eks.us-east-1.amazonaws.com/id/ABCDEF0123456789:aud" = "sts.amazonaws.com"
      }
    }
    error_message = "Under IRSA, the role trusts the chart's ServiceAccount token."
  }

  assert {
    condition     = length(aws_eks_pod_identity_association.this) == 0
    error_message = "No Pod Identity association under IRSA."
  }

  assert {
    condition = (
      length([for s in jsondecode(data.aws_iam_policy_document.node[0].json).Statement : s if startswith(s.Sid, "ReadOwnNode")]) == 0 &&
      length(flatten([for s in jsondecode(data.aws_iam_policy_document.node[0].json).Statement : s.Resource if s.Sid == "ReadAll"])) == 13
    )
    error_message = "Under IRSA the token cannot tell pods apart: one statement reads the 9 node secrets, the 2 CA certificates and the probe client."
  }

  assert {
    condition = (
      output.chart_values.serviceAccount.annotations["eks.amazonaws.com/role-arn"] == "arn:aws:iam::123456789012:role/ratchet-orders-pods" && length(output.chart_values.serviceAccount.annotations) == 1 &&
      !contains(keys(local.secret_provider_classes["ratchet-ratchet-0-tls"].spec.parameters), "usePodIdentity")
    )
    error_message = "The ServiceAccount carries the role, and the classes use IRSA."
  }
}

run "external_dns_changes_only_the_zone" {
  command = plan

  variables {
    external_dns = { zone_arn = "arn:aws:route53:::hostedzone/Z0123456789ABCDEFGHIJ" }
  }

  assert {
    condition = (
      aws_eks_pod_identity_association.this["external_dns"].namespace == "external-dns" &&
      aws_eks_pod_identity_association.this["external_dns"].service_account == "external-dns" &&
      jsondecode(data.aws_iam_policy_document.trust["external_dns"].json).Statement[0].Condition.StringEquals["aws:RequestTag/kubernetes-service-account"] == "external-dns"
    )
    error_message = "external-dns gets its own role, trusted by its own ServiceAccount."
  }

  assert {
    condition = {
      for s in jsondecode(data.aws_iam_policy_document.external_dns[0].json).Statement : s.Sid => flatten([s.Resource])
      } == {
      ChangeNodeRecords = ["arn:aws:route53:::hostedzone/Z0123456789ABCDEFGHIJ"]
      ListZones         = ["*"]
    }
    error_message = "external-dns changes records in the nodes' zone alone; only the zone list is account-wide."
  }
}

run "ebs_csi_driver_gets_the_data_volume_key" {
  command = plan

  variables {
    data_volume              = { size_gib = 50, kms_key_arn = "arn:aws:kms:us-east-1:123456789012:key/99999999-8888-7777-6666-555555555555" }
    ebs_csi_driver_role_name = "AmazonEKS_EBS_CSI_DriverRole"
  }

  assert {
    condition = (
      aws_iam_role_policy.ebs_kms[0].role == "AmazonEKS_EBS_CSI_DriverRole" &&
      [for s in jsondecode(data.aws_iam_policy_document.ebs_kms[0].json).Statement : s.Condition if s.Sid == "GrantForVolumes"] == [{ Bool = { "kms:GrantIsForAWSResource" = "true" } }]
    )
    error_message = "The driver's role may use the key, and grant it only to AWS resources."
  }

  assert {
    condition     = local.storage_class.parameters.kmsKeyId == "arn:aws:kms:us-east-1:123456789012:key/99999999-8888-7777-6666-555555555555" && output.chart_values.persistence.size == "50Gi"
    error_message = "The volumes are encrypted with the data volume key, at the size asked for."
  }
}

run "no_identity_leaves_the_certificates_to_the_operator" {
  command = plan

  variables {
    identity           = "none"
    secrets_store_csi  = false
    load_balancers     = null
    admin_principal    = "spiffe://example.org/ops/admin"
    admin_secret_name  = "ratchet-admin"
    health_secret_name = "ratchet-monitor"
    server_version     = "0.1.0-rc.1"
  }

  assert {
    condition = (
      length(aws_iam_role.this) == 0 && length(aws_iam_role_policy.node) == 0 &&
      output.secret_provider_classes == "" && output.node_role_arn == null
    )
    error_message = "No role and no SecretProviderClass when the certificates come from elsewhere."
  }

  assert {
    condition = (
      output.chart_values.nodes["ratchet-0"] == { host = "ratchet-0.ratchet.internal", role = "clustered", zone = "us-east-1a" } &&
      !contains(keys(output.chart_values), "tls") && !contains(keys(output.chart_values), "kek") &&
      !contains(keys(output.chart_values), "service") &&
      output.chart_values.adminPrincipal == "spiffe://example.org/ops/admin" &&
      output.chart_values.found == { adminSecret = { secretName = "ratchet-admin" } } &&
      output.chart_values.health == { secretName = "ratchet-monitor" } &&
      output.chart_values.image == { tag = "0.1.0-rc.1" }
    )
    error_message = "Without CSI or load balancers, the chart keeps its own volumes, KEK encoding and Services, and gets the admin, probe and image values."
  }
}

# The pods' policy is inline, at most 10,240 bytes: 16 clustered nodes and 4 read replicas with
# long names, a long cluster name and two probe clients still fit.
run "twenty_nodes_fit_in_the_inline_policy" {
  command = plan

  variables {
    name     = "a-cluster-name-of-thirty-two-ch"
    fullname = "ratchet-server-for-orders"
    nodes    = { for i in range(20) : "ratchet-node-${i}" => { host = "ratchet-node-${i}.a-long-zone-name.example.internal", zone = "us-east-1a" } }
    pki = {
      secret_name_prefix = "ratchet/a-cluster-name-of-thirty-two-ch"
      kms_key_arn        = "arn:aws:kms:us-east-1:123456789012:key/11111111-2222-3333-4444-555555555555"
      ca_cert_secret_arns = {
        nodes   = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/a-cluster-name-of-thirty-two-ch/ca/nodes/cert-AAAAAA"
        clients = "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/a-cluster-name-of-thirty-two-ch/ca/clients/cert-BBBBBB"
      }
      node_secret_arns = {
        for i in range(20) : "ratchet-node-${i}" => {
          for f in ["cert", "key", "kek"] : f => "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/a-cluster-name-of-thirty-two-ch/node/ratchet-node-${i}/${f}-ABCDEF"
        }
      }
      node_policy_json = {
        for i in range(20) : "ratchet-node-${i}" => jsonencode({
          Statement = [{
            Action = ["secretsmanager:GetSecretValue"]
            Resource = concat(
              [for f in ["cert", "key", "kek"] : "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/a-cluster-name-of-thirty-two-ch/node/ratchet-node-${i}/${f}-ABCDEF"],
              [for p in ["client/monitor/cert", "client/monitor/key", "client/probe/cert", "client/probe/key"] : "arn:aws:secretsmanager:us-east-1:123456789012:secret:ratchet/a-cluster-name-of-thirty-two-ch/${p}-ABCDEF"],
            )
          }]
        })
      }
    }
  }

  assert {
    condition     = length(data.aws_iam_policy_document.node[0].minified_json) < 10240
    error_message = "The pods' inline policy is ${length(data.aws_iam_policy_document.node[0].minified_json)} bytes, over IAM's 10,240."
  }
}

run "refuses_nodes_that_pki_does_not_have" {
  command = plan

  variables {
    nodes = {
      ratchet-0 = { host = "ratchet-0.ratchet.internal" }
      ratchet-9 = { host = "ratchet-9.ratchet.internal" }
    }
  }

  expect_failures = [var.pki]
}

run "refuses_a_statefulset_name_over_52_characters" {
  command = plan

  # 40 + 1 + 12 = 53. (They are not pki's nodes either, but var.pki's check, which reads
  # var.nodes, does not run while var.nodes is invalid.)
  variables {
    fullname = "ratchet-server-for-the-orders-cluster-xy"
    nodes    = { ratchet-node-0 = { host = "ratchet-node-0.ratchet.internal" } }
  }

  expect_failures = [var.nodes]
}

run "refuses_irsa_without_the_oidc_provider" {
  command = plan

  variables {
    identity = "irsa"
  }

  expect_failures = [var.oidc_provider_arn]
}

run "refuses_csi_volumes_without_a_role" {
  command = plan

  variables {
    identity = "none"
  }

  expect_failures = [var.secrets_store_csi]
}

run "refuses_external_dns_without_a_role" {
  command = plan

  variables {
    identity          = "none"
    secrets_store_csi = false
    external_dns      = { zone_arn = "arn:aws:route53:::hostedzone/Z0123456789ABCDEFGHIJ" }
  }

  expect_failures = [var.external_dns]
}
