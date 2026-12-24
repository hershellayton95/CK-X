# Contributing to CK-X Simulator

Thank you for helping improve CK-X. Contributions of labs, code, bug fixes, and
documentation are welcome.

## Quick start

1. Fork and clone the repository:
   <https://github.com/hershellayton95/CK-X>
2. Follow the [Local development guide](../getting-started/local-development.md).
3. Create a branch for your change.
4. Test your change and open a pull request using the repository template.

## Community

- Join the [Discord community](https://discord.gg/6FPQMXNgG9).
- Use GitHub issues for bug reports and feature or lab proposals.

## Rules

### Original content only

- Do not copy official exam questions.
- Create original practice scenarios that teach the underlying concepts.
- Do not reproduce material that you do not have permission to distribute.

### Labs

- Follow the [Adding labs guide](adding-labs.md).
- Include setup and verification scripts, and a complete `answers.md`.
- Credit the upstream source when adapting an external lab, following existing
  `labs.json` descriptions.
- Test new labs in single-environment mode and with
  `MULTISESSION_ENABLED=true` (at least two concurrent sessions).

### Code and documentation

- Match existing style and keep changes focused.
- Write clear commit messages.
- Add or update tests for behavior changes. Run `cd facilitator && npm test`.
- Update the relevant files under [`docs/`](../README.md) when behavior,
  configuration, or operations change.

## Pull requests

The [PR template](../../.github/PULL_REQUEST_TEMPLATE.md) asks for a summary,
change type, test steps, acceptance criteria, and lab evidence where relevant.
Include command output or logs for test claims.

## License

By contributing, you agree that your contributions are licensed under the
project's Business Source License 1.1 (BSL 1.1); see
[`LICENSE`](../../LICENSE). Commercial/production usage and SaaS monetization
require a separate commercial license from Sailor.sh.
