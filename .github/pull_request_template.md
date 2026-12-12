## What changed

<!-- What the change does and why. Name the issue it resolves, as "Fixes" followed by its number. -->

## How it was tested

<!-- The checks and tests run (terraform test, the integration tests against moto, a real account), and their versions. -->

## Checklist

- [ ] `terraform fmt`, `validate`, tflint and trivy are clean.
- [ ] `terraform test` covers the change, including inputs that must be refused.
- [ ] A changed module README is regenerated with terraform-docs.
- [ ] No private key or secret value reaches the state through a stored attribute.
- [ ] New names follow the design rules: named from `ratchet` and the cluster name, and never with the `ui` segment the UI module reserves.
- [ ] A new submodule, a shared name or a larger design was agreed in an issue first.
