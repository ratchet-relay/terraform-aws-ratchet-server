# Integration tests

These apply the modules against [moto](https://github.com/getmoto/moto), a local emulator of the
AWS APIs, and check what they made. No AWS account is needed.

| Fixture | What it checks |
|---------|----------------|
| `pki_generated` | Both CAs made by the module: path lengths, every certificate verifies against its CA and matches its key, URI SANs and EKUs, 32-byte KEKs, no key or KEK in the state, end dates in `certificate_expiry` that match each certificate, a clean second plan. Then `key_version = 2`: node and client keys change, CA keys and KEKs stay. |
| `pki_brought_ca` | A node CA made with openssl: no CA key secret is made, node certificates verify against it, the CA's earlier end date is the node's in `node_certificate_expiry`, a clean second plan. |
| `pki_offline` | Both CAs offline, their keys kept by the test, which signs the CSRs as `rr_certgen` does. Before signing: no CA key secret, a key and no certificate for each node, `null` end dates, a clean second plan. After: every certificate verifies, matches its key and has the right URI SAN and EKU, with nothing left to sign. Then the renewal window lists stored certificates again; a certificate for another node's key is not stored; and `key_version = 2` lists every path again while the old certificates stay in their secrets, until the new ones are signed and stored. No private key, CA key included, in the state. |
| `wiring` | `dns` names → `pki` → stand-in instances → `dns` records, with no dependency cycle; a zone and a KMS key made in the same apply; an existing zone of another name is refused. |
| `ec2_cluster` | The root module: three clustered nodes in three zones and a read replica. Endpoints, a fixed IP, the founding commands, `rr.conf` (and `rrd --check` on it when `rrd` is on the `PATH`), a clean second plan, and the image of `server_version`, and a rolling upgrade: one node's own version, then the cluster's, each replacing only its instances while every node keeps its IP and data volume. Monitoring, with the replica held back: a log stream for each reporting node, status check alarms on each node's current instance (also after the replacements), a certificate alarm for each reporting node, every alarm notifying the topic; then turning on the replica's monitoring replaces the replica alone. |
| `restore` | A standalone node restored from a snapshot of its data volume: the volume carries `ratchet:volume = data`; the restore makes a new volume from the snapshot, replaces the instance, keeps the node's address, and leaves a final snapshot of the old volume; dropping `restore_snapshot_id` afterwards changes nothing. |

Each fixture is destroyed at the end, which tests the destroy path too.

## Run them

```sh
docker run -d --rm --name moto -p 5055:5000 -e MOTO_IAM_LOAD_MANAGED_POLICIES=true \
	motoserver/moto:5.2.7
tests/integration/run.sh                          # the latest provider versions
PROVIDER_PINS=minimum tests/integration/run.sh    # the lowest versions the modules allow
TESTS=test_restore tests/integration/run.sh       # one test, by its function name
docker stop moto
```

Port 5055, not moto's 5000: on macOS, port 5000 belongs to the AirPlay receiver.

moto misreports a few things, which the checks allow for and nothing more: it drops a private
zone's VPC association, it returns a rule that references its own security group as
`account/sg-...` without its description, and it keeps a terminated instance's primary network
interface attached, so `ec2_cluster` removes the interfaces from the state before its destroy.
`MOTO_IAM_LOAD_MANAGED_POLICIES=true` gives moto the AWS managed policies, such as
`AmazonSSMManagedInstanceCore`.

`PROVIDER_PINS=minimum` pins each provider, in each fixture, to the lowest version that the
modules the fixture uses allow: `minimum_versions.py FIXTURE` reads the fixture's own constraints
and those of every local module it calls. So `pki_generated`, `pki_brought_ca` and `wiring` run
at the aws minimum of `pki` and `dns`, and `ec2_cluster` at the root module's. Run it with the
Terraform version that `required_version` names, as CI does. It needs `terraform`, `openssl` and `python3`, with no
Python packages.

## Limits of moto

- It does not enforce IAM, so `node_policy_json` is not tested here.
- It does not keep a hosted zone's VPC association, so `wiring` skips the second-plan check.
- It does not boot instances, so no log reaches CloudWatch and no node publishes its metric.
- It has no Data Lifecycle Manager, so the backup policy is tested by plan only.

These need a real AWS account; see the plan for nightly tests in the root README.

## In CI

`.github/workflows/integration.yml` runs both version sets in the merge queue, or by hand
(Actions → Integration → Run workflow). On a pull request the matrix is skipped, and the job
`integration result` passes; make that job the required check, not the matrix jobs.
