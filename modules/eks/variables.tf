variable "name" {
  description = "Name of the Ratchet Relay cluster, as in the pki and backup modules. Tags the data volumes `ratchet:cluster = <name>` and names the IAM roles."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{0,31}$", var.name))
    error_message = "name must be 1 to 32 lowercase letters, digits or '-', starting with a letter or digit."
  }
}

variable "cluster_name" {
  description = "Name of the existing EKS cluster that runs the chart. The Pod Identity associations are made in it, and the roles' trust policies accept no other cluster."
  type        = string
}

variable "namespace" {
  description = "Kubernetes namespace of the chart's release."
  type        = string
  default     = "ratchet"

  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", var.namespace))
    error_message = "namespace must be a DNS label: lowercase letters, digits and '-'."
  }
}

variable "fullname" {
  description = <<-EOT
    The chart's fullnameOverride, which chart_values sets. It names the StatefulSets, so each
    node's pod is `<fullname>-<node>-0`, and the ServiceAccount, `<fullname>`. The secret policy
    matches pods by these names: install the chart with the values from chart_values, or the
    pods read nothing.
  EOT
  type        = string
  default     = "ratchet"

  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]{0,38}[a-z0-9])?$", var.fullname))
    error_message = "fullname must be a DNS label of at most 40 characters, as the chart truncates it there."
  }
}

variable "nodes" {
  description = <<-EOT
    The nodes, by name, as in the pki module: { host, zone, role }. host is the address in the
    node's certificate, usually the dns module's FQDN. zone is the availability zone the node's
    pod and volume stay in (rr.conf zone): give each node one, since an EBS volume cannot leave
    its zone. role is standalone, clustered (default) or read_replica.
  EOT
  type = map(object({
    host = string
    zone = optional(string)
    role = optional(string, "clustered")
  }))

  validation {
    condition     = length(var.nodes) > 0
    error_message = "Give at least one node."
  }

  validation {
    condition     = alltrue([for k in keys(var.nodes) : can(regex("^[a-z0-9]([a-z0-9-]*[a-z0-9])?$", k))])
    error_message = "Each node name must be a DNS label: lowercase letters, digits and '-'."
  }

  # A StatefulSet's name goes into its pods' controller-revision-hash label, which leaves it 52
  # characters. Its name is <fullname>-<node>.
  validation {
    condition     = alltrue([for k in keys(var.nodes) : length(var.fullname) + 1 + length(k) <= 52])
    error_message = "Each node's StatefulSet, <fullname>-<node>, must be at most 52 characters: shorten fullname or the node names."
  }

  validation {
    condition     = alltrue([for n in values(var.nodes) : contains(["standalone", "clustered", "read_replica"], n.role)])
    error_message = "Each node's role must be standalone, clustered or read_replica."
  }
}

variable "pki" {
  description = <<-EOT
    The pki module's outputs: pass the module itself, `pki = module.pki`. The pods read their
    certificates, keys and KEKs from its secrets, under the rights of its node_policy_json.
  EOT
  type = object({
    secret_name_prefix  = string
    kms_key_arn         = string
    ca_cert_secret_arns = object({ nodes = string, clients = string })
    node_secret_arns    = map(object({ cert = string, key = string, kek = string }))
    node_policy_json    = map(string)
  })

  validation {
    condition     = sort(keys(var.pki.node_secret_arns)) == sort(keys(var.pki.node_policy_json))
    error_message = "pki.node_secret_arns and pki.node_policy_json must name the same nodes: pass the pki module's outputs."
  }

  validation {
    condition     = sort(keys(var.pki.node_secret_arns)) == sort(keys(var.nodes))
    error_message = "nodes must name the same nodes as the pki module."
  }
}

variable "identity" {
  description = <<-EOT
    How the pods get AWS credentials to read their secrets. pod_identity (default): EKS Pod
    Identity, and each pod reads only its own node's certificate, key and KEK, matched by the
    session tag kubernetes-pod-name. The cluster needs the eks-pod-identity-agent add-on. irsa:
    an IAM role for the service account; the token names the ServiceAccount, not the pod, so
    every pod can read every node's key and KEK. none: no role; the certificates come from
    elsewhere, such as cert-manager.
  EOT
  type        = string
  default     = "pod_identity"

  validation {
    condition     = contains(["pod_identity", "irsa", "none"], var.identity)
    error_message = "identity must be pod_identity, irsa or none."
  }
}

variable "oidc_provider_arn" {
  description = "ARN of the cluster's IAM OIDC provider, for identity = irsa."
  type        = string
  default     = null

  validation {
    condition     = var.oidc_provider_arn == null || can(regex("^arn:aws[a-z-]*:iam::[0-9]{12}:oidc-provider/.+", coalesce(var.oidc_provider_arn, "-")))
    error_message = "oidc_provider_arn must be an IAM OIDC provider ARN."
  }

  validation {
    condition     = (var.identity == "irsa") == (var.oidc_provider_arn != null)
    error_message = "Give oidc_provider_arn exactly when identity is irsa."
  }
}

variable "secrets_store_csi" {
  description = <<-EOT
    Mount each node's certificate, key and KEK, and the CA certificates, from Secrets Manager
    through the Secrets Store CSI driver and its AWS provider, which the cluster needs. The module
    outputs the SecretProviderClass manifests and sets the chart's volumes. false: chart_values
    leaves the certificates to the chart's defaults, Secrets you make or cert-manager writes.
  EOT
  type        = bool
  default     = true

  validation {
    condition     = !var.secrets_store_csi || var.identity != "none"
    error_message = "secrets_store_csi needs a role to read the secrets: set identity to pod_identity or irsa."
  }
}

variable "admin_principal" {
  description = "SPIFFE ID of the admin client (the chart's adminPrincipal), which the founding Job uses. Usually the pki module's admin client ID. null: set it in your own values."
  type        = string
  default     = null
}

variable "admin_secret_name" {
  description = "Kubernetes Secret with the admin client's certificate and key (tls.crt, tls.key), for the founding Job (found.adminSecret.secretName). The chart reads it as a Secret only. null: set it in your own values."
  type        = string
  default     = null
}

variable "health_secret_name" {
  description = "Kubernetes Secret with a monitor client's certificate and key (tls.crt, tls.key), for the rr_health readiness probe (health.secretName). null: the probe only checks that the listener takes connections."
  type        = string
  default     = null
}

variable "server_version" {
  description = "Server image tag without the v, such as 0.1.0-rc.1, for the chart's image.tag. null: the chart's appVersion."
  type        = string
  default     = null
}

variable "data_volume" {
  description = <<-EOT
    Each node's gp3 data volume: { size_gib, iops, throughput, kms_key_arn }. kms_key_arn null
    uses the account's default EBS key. Volumes are tagged ratchet:cluster = <name> and
    ratchet:volume = data, so the backup module snapshots them as it does on EC2.
  EOT
  type = object({
    size_gib    = optional(number, 100)
    iops        = optional(number, 3000)
    throughput  = optional(number, 125)
    kms_key_arn = optional(string)
  })
  default  = {}
  nullable = false

  validation {
    condition     = var.data_volume.size_gib >= 1 && floor(var.data_volume.size_gib) == var.data_volume.size_gib
    error_message = "data_volume.size_gib must be a whole number of GiB."
  }
}

variable "storage_class_name" {
  description = "Name of the storage class the chart makes for the data volumes. Storage classes are cluster-wide. null: ratchet-<name>."
  type        = string
  default     = null
}

variable "ebs_csi_driver_role_name" {
  description = "Name of the EBS CSI driver's IAM role. With data_volume.kms_key_arn, the module gives it the rights on that key that the driver needs to make and attach encrypted volumes; the key's policy must let the account's IAM policies grant them. null: grant them yourself."
  type        = string
  default     = null
}

variable "load_balancers" {
  description = <<-EOT
    A Service per node of type LoadBalancer, through the AWS Load Balancer Controller: an NLB
    with IP targets, internal unless internal = false, open to source_ranges (empty: anywhere
    the NLB is reachable). Each Service carries the external-dns hostname annotation for its
    node's host. null: no Services per node; then the hosts must resolve to the pods another way.
  EOT
  type = object({
    internal      = optional(bool, true)
    source_ranges = optional(list(string), [])
  })
  default = {}
}

variable "external_dns" {
  description = <<-EOT
    A role for external-dns, limited to the dns module's zone: { zone_arn, namespace,
    service_account }, where external-dns runs. It uses the same kind of identity as the pods,
    pod_identity or irsa. null: none.
  EOT
  type = object({
    zone_arn        = string
    namespace       = optional(string, "external-dns")
    service_account = optional(string, "external-dns")
  })
  default = null

  validation {
    condition     = var.external_dns == null || can(regex("^arn:aws[a-z-]*:route53:::hostedzone/[A-Z0-9]+$", try(var.external_dns.zone_arn, "")))
    error_message = "external_dns.zone_arn must be a Route53 hosted zone ARN, such as the dns module's zone_arn."
  }

  validation {
    condition     = var.external_dns == null || var.identity != "none"
    error_message = "external_dns needs identity pod_identity or irsa: its role uses the same kind of identity."
  }
}

variable "tags" {
  description = "Tags for every AWS resource. The data volumes get the storage class's tags only."
  type        = map(string)
  default     = {}
}
