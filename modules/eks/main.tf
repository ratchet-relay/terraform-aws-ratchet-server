# The AWS side of a Ratchet Relay cluster on an existing EKS cluster, for the Helm chart
# ratchet-relay/helm-chart-ratchet-server: the pods' IAM role and its Pod Identity association,
# external-dns's role, and the settings the chart needs, as chart_values. Nothing here talks to
# Kubernetes: the chart, and the SecretProviderClass manifests this module outputs, are applied
# with kubectl or Helm, or by whatever deploys the cluster's workloads.

data "aws_region" "current" {}

locals {
  pod_identity = var.identity == "pod_identity"
  irsa         = var.identity == "irsa"

  # The chart names each node's StatefulSet <fullname>-<node>, and its one pod <fullname>-<node>-0.
  # Its ServiceAccount is <fullname>, with fullnameOverride set.
  service_account = var.fullname
  pod_names       = { for k in keys(var.nodes) : k => "${var.fullname}-${k}-0" }

  # What each pod needs alone: its node's certificate, key and KEK.
  node_own_arns = { for k, s in var.pki.node_secret_arns : k => [s.cert, s.key, s.kek] }

  # The same three as one resource: pki names them <prefix>/node/<node>/{cert,key,kek}, and makes
  # nothing else under that path. The slash keeps ratchet-1 from matching ratchet-10. Three ARNs
  # a node would put 16 clustered nodes and 4 replicas over IAM's 10,240 bytes of inline policy.
  node_path_arns = {
    for k, s in var.pki.node_secret_arns : k => "${split(":secret:", s.cert)[0]}:secret:${var.pki.secret_name_prefix}/node/${k}/*"
  }

  # What every pod may read: the rest of the secrets in pki's node policies, which are the CA
  # certificates and the probe clients (node_readable_clients), and the CA certificates in any
  # case. Taken from node_policy_json, so the rights stay those that pki gives a node.
  policy_secret_arns = flatten([
    for d in values(var.pki.node_policy_json) : [
      for s in jsondecode(d).Statement : s.Resource
      if contains(flatten([s.Action]), "secretsmanager:GetSecretValue")
    ]
  ])
  shared_secret_arns = sort(setunion(
    setsubtract(local.policy_secret_arns, flatten(values(local.node_own_arns))),
    values(var.pki.ca_cert_secret_arns),
  ))

  # The identities to make: the nodes' pods, and external-dns.
  roles = merge(
    var.identity == "none" ? {} : {
      node = {
        name            = "ratchet-${var.name}-pods"
        description     = "Ratchet Relay ${var.name}: the server pods on EKS ${var.cluster_name}"
        namespace       = var.namespace
        service_account = local.service_account
      }
    },
    var.external_dns == null ? {} : {
      external_dns = {
        name            = "ratchet-${var.name}-external-dns"
        description     = "Ratchet Relay ${var.name}: external-dns on EKS ${var.cluster_name}, for the nodes' zone"
        namespace       = var.external_dns.namespace
        service_account = var.external_dns.service_account
      }
    },
  )

  # The OIDC issuer, without https://, as the IRSA condition keys name it.
  oidc_issuer = local.irsa ? split("oidc-provider/", var.oidc_provider_arn)[1] : null
}

# ---------------------------------------------------------------------------------------------
# Roles. Under Pod Identity, the EKS agent takes the role with session tags that name the cluster,
# namespace, ServiceAccount and pod; the trust policy accepts only this cluster's ServiceAccount.
# Under IRSA, the ServiceAccount's token is the credential.

data "aws_iam_policy_document" "trust" {
  for_each = local.roles

  dynamic "statement" {
    for_each = local.pod_identity ? [1] : []

    content {
      sid     = "EksPodIdentity"
      actions = ["sts:AssumeRole", "sts:TagSession"]

      principals {
        type        = "Service"
        identifiers = ["pods.eks.amazonaws.com"]
      }

      condition {
        test     = "StringEquals"
        variable = "aws:RequestTag/eks-cluster-name"
        values   = [var.cluster_name]
      }

      condition {
        test     = "StringEquals"
        variable = "aws:RequestTag/kubernetes-namespace"
        values   = [each.value.namespace]
      }

      condition {
        test     = "StringEquals"
        variable = "aws:RequestTag/kubernetes-service-account"
        values   = [each.value.service_account]
      }
    }
  }

  dynamic "statement" {
    for_each = local.irsa ? [1] : []

    content {
      sid     = "Irsa"
      actions = ["sts:AssumeRoleWithWebIdentity"]

      principals {
        type        = "Federated"
        identifiers = [var.oidc_provider_arn]
      }

      condition {
        test     = "StringEquals"
        variable = "${local.oidc_issuer}:sub"
        values   = ["system:serviceaccount:${each.value.namespace}:${each.value.service_account}"]
      }

      condition {
        test     = "StringEquals"
        variable = "${local.oidc_issuer}:aud"
        values   = ["sts.amazonaws.com"]
      }
    }
  }
}

resource "aws_iam_role" "this" {
  for_each = local.roles

  name               = each.value.name
  description        = each.value.description
  assume_role_policy = data.aws_iam_policy_document.trust[each.key].json
  tags               = var.tags
}

resource "aws_eks_pod_identity_association" "this" {
  for_each = local.pod_identity ? local.roles : {}

  cluster_name    = var.cluster_name
  namespace       = each.value.namespace
  service_account = each.value.service_account
  role_arn        = aws_iam_role.this[each.key].arn
  tags            = var.tags
}

# ---------------------------------------------------------------------------------------------
# What the pods may read. Under Pod Identity, a node's own secrets only by its pod, whose name
# the session tag kubernetes-pod-name carries. Under IRSA every pod has the same credentials, so
# the role reads every node's secrets.

locals {
  node_index = { for i, k in sort(keys(var.nodes)) : k => i }
}

data "aws_iam_policy_document" "node" {
  count = var.identity == "none" ? 0 : 1

  dynamic "statement" {
    for_each = local.pod_identity ? local.node_index : {}

    content {
      sid       = "ReadOwnNode${statement.value}"
      actions   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
      resources = [local.node_path_arns[statement.key]]

      condition {
        test     = "StringEquals"
        variable = "aws:PrincipalTag/kubernetes-pod-name"
        values   = [local.pod_names[statement.key]]
      }
    }
  }

  statement {
    sid     = local.pod_identity ? "ReadShared" : "ReadAll"
    actions = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
    resources = local.pod_identity ? local.shared_secret_arns : sort(distinct(concat(
      flatten(values(local.node_own_arns)), local.shared_secret_arns,
    )))
  }

  statement {
    sid       = "DecryptRatchetSecrets"
    actions   = ["kms:Decrypt"]
    resources = [var.pki.kms_key_arn]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["secretsmanager.${data.aws_region.current.region}.amazonaws.com"]
    }
  }
}

# Inline: an inline policy may hold 10,240 bytes, against 6,144 for a managed one. A node's
# statement is about 350: 16 clustered nodes and 4 read replicas fit (see the tests).
resource "aws_iam_role_policy" "node" {
  count = var.identity == "none" ? 0 : 1

  name   = "read-ratchet-secrets"
  role   = aws_iam_role.this["node"].id
  policy = data.aws_iam_policy_document.node[0].json
}

# ---------------------------------------------------------------------------------------------
# external-dns: the records of the nodes' zone, and the zone list, which it reads to find the
# zone and which IAM cannot limit to one zone.

data "aws_iam_policy_document" "external_dns" {
  count = var.external_dns == null ? 0 : 1

  statement {
    sid = "ChangeNodeRecords"
    actions = [
      "route53:ChangeResourceRecordSets",
      "route53:ListResourceRecordSets",
      "route53:ListTagsForResource",
      "route53:ListTagsForResources",
    ]
    resources = [var.external_dns.zone_arn]
  }

  statement {
    sid       = "ListZones"
    actions   = ["route53:ListHostedZones"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "external_dns" {
  count = var.external_dns == null ? 0 : 1

  name   = "ratchet-zone-records"
  role   = aws_iam_role.this["external_dns"].id
  policy = data.aws_iam_policy_document.external_dns[0].json
}

# ---------------------------------------------------------------------------------------------
# The EBS CSI driver makes and attaches the data volumes. With a customer managed key, it needs
# grants on that key for EC2, as the driver's documentation lists.

locals {
  ebs_kms = var.ebs_csi_driver_role_name != null && var.data_volume.kms_key_arn != null
}

data "aws_iam_policy_document" "ebs_kms" {
  count = local.ebs_kms ? 1 : 0

  statement {
    sid       = "GrantForVolumes"
    actions   = ["kms:CreateGrant", "kms:ListGrants", "kms:RevokeGrant"]
    resources = [var.data_volume.kms_key_arn]

    condition {
      test     = "Bool"
      variable = "kms:GrantIsForAWSResource"
      values   = ["true"]
    }
  }

  statement {
    sid = "UseForVolumes"
    actions = [
      "kms:Encrypt",
      "kms:Decrypt",
      "kms:ReEncrypt*",
      "kms:GenerateDataKey*",
      "kms:DescribeKey",
    ]
    resources = [var.data_volume.kms_key_arn]
  }
}

resource "aws_iam_role_policy" "ebs_kms" {
  count = local.ebs_kms ? 1 : 0

  name   = "ratchet-${var.name}-data-volume-key"
  role   = var.ebs_csi_driver_role_name
  policy = data.aws_iam_policy_document.ebs_kms[0].json
}

# ---------------------------------------------------------------------------------------------
# What Kubernetes gets: the storage class, the SecretProviderClasses and the chart's values.

locals {
  storage_class = {
    name        = coalesce(var.storage_class_name, "ratchet-${var.name}")
    provisioner = "ebs.csi.aws.com"
    # The EBS CSI driver's parameters, all strings. The tags are what the backup module's
    # snapshot policy selects, as on an EC2 node's data volume.
    parameters = merge(
      {
        type               = "gp3"
        iops               = tostring(var.data_volume.iops)
        throughput         = tostring(var.data_volume.throughput)
        encrypted          = "true"
        tagSpecification_1 = "ratchet:cluster=${var.name}"
        tagSpecification_2 = "ratchet:volume=data"
      },
      var.data_volume.kms_key_arn == null ? {} : { kmsKeyId = var.data_volume.kms_key_arn },
    )
  }

  # A SecretProviderClass per node for its TLS files, one for its KEK, and one for the CA
  # certificates, with the file names the chart reads (tls.certKey, tls.keyKey, kek.key,
  # tls.ca.nodesKey and tls.ca.clientsKey at their defaults). The files keep the driver's mode,
  # 0644 as root: the chart's prepare step runs as 10001 and copies them to 0600, and only the
  # node's own pod mounts them.
  spc_names = merge(
    { for k in keys(var.nodes) : "${k}-tls" => "${var.fullname}-${k}-tls" },
    { for k in keys(var.nodes) : "${k}-kek" => "${var.fullname}-${k}-kek" },
    { ca = "${var.fullname}-ca" },
  )
  spc_objects = merge(
    { for k, s in var.pki.node_secret_arns : "${k}-tls" => [
      { objectName = s.cert, objectAlias = "tls.crt" },
      { objectName = s.key, objectAlias = "tls.key" },
    ] },
    { for k, s in var.pki.node_secret_arns : "${k}-kek" => [
      { objectName = s.kek, objectAlias = "kek.bin" },
    ] },
    { ca = [
      { objectName = var.pki.ca_cert_secret_arns.nodes, objectAlias = "nodes-ca.pem" },
      { objectName = var.pki.ca_cert_secret_arns.clients, objectAlias = "clients-ca.pem" },
    ] },
  )
  secret_provider_classes = var.secrets_store_csi ? {
    for k, name in local.spc_names : name => {
      apiVersion = "secrets-store.csi.x-k8s.io/v1"
      kind       = "SecretProviderClass"
      metadata   = { name = name, namespace = var.namespace }
      spec = {
        provider = "aws"
        parameters = merge(
          { region = data.aws_region.current.region, objects = yamlencode(local.spc_objects[k]) },
          local.pod_identity ? { usePodIdentity = "true" } : {},
        )
      }
    }
  } : {}

  csi_volume = { for k, name in local.spc_names : k => {
    csi = {
      driver           = "secrets-store.csi.k8s.io"
      readOnly         = true
      volumeAttributes = { secretProviderClass = name }
    }
  } }

  chart_nodes = {
    for k, n in var.nodes : k => merge(
      { host = n.host, role = n.role },
      n.zone == null ? {} : { zone = n.zone },
      var.secrets_store_csi ? { tlsVolume = local.csi_volume["${k}-tls"], kekVolume = local.csi_volume["${k}-kek"] } : {},
      var.load_balancers == null ? {} : {
        service = { annotations = { "external-dns.alpha.kubernetes.io/hostname" = n.host } }
      },
    )
  }

  # Only what this module knows: a value left out keeps the chart's default, or yours, merged on
  # top with a later -f.
  chart_values = merge(
    {
      fullnameOverride = var.fullname
      nodes            = local.chart_nodes
      serviceAccount = {
        create      = true
        annotations = local.irsa ? { "eks.amazonaws.com/role-arn" = try(aws_iam_role.this["node"].arn, null) } : {}
      }
      persistence = {
        size             = "${var.data_volume.size_gib}Gi"
        storageClassName = local.storage_class.name
      }
      storageClass = merge(local.storage_class, { create = true })
    },
    var.server_version == null ? {} : { image = { tag = var.server_version } },
    var.admin_principal == null ? {} : { adminPrincipal = var.admin_principal },
    var.admin_secret_name == null ? {} : { found = { adminSecret = { secretName = var.admin_secret_name } } },
    var.health_secret_name == null ? {} : { health = { secretName = var.health_secret_name } },
    # pki stores each KEK as base64 text, and the CSI driver writes it as stored: the chart
    # decodes it (kek.encoding, in the chart since helm-chart-ratchet-server PR 2).
    var.secrets_store_csi ? { tls = { caVolume = local.csi_volume["ca"] } } : {},
    var.secrets_store_csi ? { kek = { encoding = "base64" } } : {},
    var.load_balancers == null ? {} : {
      service = {
        perNode = merge(
          {
            enabled           = true
            type              = "LoadBalancer"
            loadBalancerClass = "service.k8s.aws/nlb"
            annotations = {
              "service.beta.kubernetes.io/aws-load-balancer-scheme"          = var.load_balancers.internal ? "internal" : "internet-facing"
              "service.beta.kubernetes.io/aws-load-balancer-nlb-target-type" = "ip"
            }
          },
          length(var.load_balancers.source_ranges) == 0 ? {} : { loadBalancerSourceRanges = var.load_balancers.source_ranges },
        )
      }
    },
  )
}
