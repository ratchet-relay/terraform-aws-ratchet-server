# Contributing

Contributions are welcome through pull requests to `main`. Nobody pushes to `main` directly.

## License of contributions

The module is licensed under the Apache License, version 2.0 (`LICENSE`). There is no separate
agreement to sign: as section 5 of that license says, what you submit is licensed under it too.
You keep the copyright in your work.

## Issues

Report a bug or a feature request through the issue forms. Report a security problem privately,
through
[the security report form](https://github.com/ratchet-relay/terraform-aws-ratchet-server/security/advisories/new),
never in a public issue.

## Checks

Every push and pull request runs the static checks (`terraform fmt` and `validate`, tflint with
the AWS rules, trivy, terraform-docs up to date) and the offline unit tests (`terraform test`).
When you merge, the merge queue also runs the integration tests against moto, at the newest and at
the lowest Terraform and provider versions the modules allow, before `main` moves. README.md,
"Tests", says what each layer covers.

## Before you open a pull request

- Discuss a new submodule, a change to a name or secret layout that the UI module shares, or a
  larger design change in an issue first.
- Follow the design rules in README.md: names come from `ratchet` and the cluster name, no name
  takes the `ui` segment, and no key passes through the state.
- Run `terraform fmt -recursive`, tflint and `terraform test` in the module you change, and
  regenerate its README: `terraform-docs --config .terraform-docs.yml modules/<name>`.
- Add tests for what you change, including inputs that must be refused.
- Keep a pull request to one change.
