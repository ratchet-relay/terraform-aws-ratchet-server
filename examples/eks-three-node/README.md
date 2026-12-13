# eks-three-node

A three-node Ratchet Relay cluster on an existing EKS cluster, one node per availability zone,
with CAs you bring. Terraform makes the AWS side: the private zone (`dns`), certificates and KEKs
in Secrets Manager (`pki`), daily snapshots of the data volumes (`backup`), and the pods' and
external-dns's roles (`eks`). The Helm chart
[ratchet-relay/helm-chart-ratchet-server](https://github.com/ratchet-relay/helm-chart-ratchet-server)
runs the nodes.

The chart must have `kek.encoding`, from
[helm-chart-ratchet-server PR 2](https://github.com/ratchet-relay/helm-chart-ratchet-server/pull/2)
on: the pods decode the KEK, which Secrets Manager holds as base64 text.

## 1. The cluster

The EKS cluster needs the eks-pod-identity-agent and aws-ebs-csi-driver add-ons, the Secrets
Store CSI driver with its AWS provider, the AWS Load Balancer Controller, and external-dns in
namespace `external-dns` with ServiceAccount `external-dns`, run with
`--provider=aws --aws-zone-type=private --domain-filter=ratchet.internal`.

## 2. Bring the CAs

Make a node CA and a client CA, and put each key in Secrets Manager. The node CA must have
`pathlen:0`. The pki module's README has the openssl commands. Only the principal that runs
Terraform needs to read the keys.

## 3. Apply

```sh
terraform init
terraform apply \
  -var cluster_name=prod -var vpc_id=vpc-... \
  -var 'zones=["us-east-1a","us-east-1b","us-east-1c"]' \
  -var 'client_cidr_blocks=["10.0.0.0/16"]' \
  -var node_ca_cert_file=nodes-ca.pem -var node_ca_key_secret_arn=arn:... \
  -var client_ca_cert_file=clients-ca.pem -var client_ca_key_secret_arn=arn:...
```

`client_cidr_blocks` must include the pods' own addresses: the nodes dial each other through
their NLBs.

## 4. The admin and monitor Secrets

The founding Job and the readiness probe read the admin and monitor clients from Kubernetes
Secrets. Make them from `client_secret_arns`:

```sh
kubectl create namespace ratchet
for c in admin monitor; do
  aws secretsmanager get-secret-value --query SecretString --output text \
    --secret-id "$(terraform output -json client_secret_arns | jq -r .$c.cert)" > $c.pem
  aws secretsmanager get-secret-value --query SecretString --output text \
    --secret-id "$(terraform output -json client_secret_arns | jq -r .$c.key)" > $c.key
  kubectl -n ratchet create secret tls ratchet-$c --cert=$c.pem --key=$c.key
done
rm -f admin.pem admin.key monitor.pem monitor.key
```

## 5. Install the chart

```sh
terraform output -raw secret_provider_classes | kubectl apply -f -
terraform output -raw chart_values > eks-values.yaml
helm install ratchet ../helm-chart-ratchet-server/charts/ratchet-server -n ratchet -f eks-values.yaml
kubectl -n ratchet logs -l app.kubernetes.io/component=found -f
```

The founding Job runs `rr_cluster start-cluster` once every node takes connections. Then use the
admin client to give the monitor client an ACL rule with monitor on `"*"`, and the readiness
probe passes.
