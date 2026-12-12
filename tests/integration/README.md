# Integration tests

These apply the modules against [moto](https://github.com/getmoto/moto), a local emulator of the
AWS APIs, and check what they made. No AWS account is needed.

| Fixture | What it checks |
|---------|----------------|
| `pki_generated` | Both CAs made by the module: path lengths, every certificate verifies against its CA and matches its key, URI SANs and EKUs, 32-byte KEKs, no key or KEK in the state, a clean second plan. Then `key_version = 2`: node and client keys change, CA keys and KEKs stay. |
| `pki_brought_ca` | A node CA made with openssl: no CA key secret is made, node certificates verify against it, a clean second plan. |
| `wiring` | `dns` names → `pki` → stand-in instances → `dns` records, with no dependency cycle; a zone and a KMS key made in the same apply; an existing zone of another name is refused. |

Each fixture is destroyed at the end, which tests the destroy path too.

## Run them

```sh
docker run -d --rm --name moto -p 5055:5000 motoserver/moto:5.2.7
tests/integration/run.sh                          # the latest provider versions
PROVIDER_PINS=minimum tests/integration/run.sh    # the lowest versions the modules allow
docker stop moto
```

Port 5055, not moto's 5000: on macOS, port 5000 belongs to the AirPlay receiver.

`PROVIDER_PINS=minimum` pins each provider to the lowest version that `modules/*/versions.tf`
allows (`minimum_versions.py` reads them). Run it with the Terraform version that
`required_version` names, as CI does. It needs `terraform`, `openssl` and `python3`, with no
Python packages.

## Limits of moto

- It does not enforce IAM, so `node_policy_json` is not tested here.
- It does not keep a hosted zone's VPC association, so `wiring` skips the second-plan check.
- It does not boot instances.

These need a real AWS account; see the plan for nightly tests in the root README.

## In CI

`.github/workflows/integration.yml` runs both version sets in the merge queue, or by hand
(Actions → Integration → Run workflow). On a pull request the matrix is skipped, and the job
`integration result` passes; make that job the required check, not the matrix jobs.
