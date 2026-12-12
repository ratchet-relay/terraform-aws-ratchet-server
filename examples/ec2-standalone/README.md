# ec2-standalone

One standalone Ratchet Relay node on EC2. Its CAs are generated in Secrets Manager, which fits a
trial and not a cluster you keep: see the pki module.

```sh
terraform init
terraform apply -var vpc_id=vpc-... -var subnet_id=subnet-... -var 'client_cidr_blocks=["10.0.0.0/16"]'
```

The subnet must reach ghcr.io and the AWS APIs, through a NAT gateway or VPC endpoints. A
standalone node needs no founding. To check it, open a Session Manager shell on `instance_id`
and run:

```sh
sudo ratchet-health          # exit 0: healthy
sudo journalctl -u ratchet   # the server log
```

The monitor client needs an ACL rule with monitor on `"*"`. Create the rule with the admin
client, whose cert and key are in `client_secret_arns`.

`terraform destroy` removes everything, including the secrets: the example sets no recovery
window and no final snapshot.
