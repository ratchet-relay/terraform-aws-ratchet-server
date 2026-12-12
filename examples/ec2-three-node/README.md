# ec2-three-node

A three-node Ratchet Relay cluster on EC2, one node per availability zone, with CAs you bring.

## 1. Bring the CAs

Make a node CA and a client CA, and put each key in Secrets Manager. The node CA must have
`pathlen:0`. The pki module's README has the openssl commands. Only the principal that runs
Terraform needs to read the keys.

## 2. Apply

```sh
terraform init
terraform apply \
  -var vpc_id=vpc-... -var 'subnet_ids=["subnet-a","subnet-b","subnet-c"]' \
  -var 'client_cidr_blocks=["10.0.0.0/16"]' \
  -var node_ca_cert_file=nodes-ca.pem -var node_ca_key_secret_arn=arn:... \
  -var client_ca_cert_file=clients-ca.pem -var client_ca_key_secret_arn=arn:...
```

The subnets must reach ghcr.io and the AWS APIs, through a NAT gateway or VPC endpoints.

## 3. Found the cluster

Each node starts and waits. From a host in the VPC, fetch the admin client's cert and key from
`client_secret_arns`, then run the command in `found_cluster`:

```sh
rr_cluster start-cluster --node=ratchet-0.ratchet.internal:7443 \
  --node=ratchet-1.ratchet.internal:7443 --node=ratchet-2.ratchet.internal:7443 \
  --cert=admin.pem --key=admin.key --ca=nodes-ca.pem
```

It exits 0 once the leader lists every node as healthy. It runs once: a node that is replaced
later keeps its data and rejoins by itself.

Then use the admin client to give the monitor client an ACL rule with monitor on `"*"`, and
`sudo ratchet-health` works on every node.
