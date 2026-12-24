# CK-X Documentation

Documentation for CK-X Simulator. Start with the [project README](../README.md)
for the feature overview and quick install commands.

## Getting started

- [Deployment](getting-started/deployment.md) — install, operate, upgrade, and
  uninstall a CK-X stack.
- [Local development](getting-started/local-development.md) — run the stack,
  rebuild individual services, inspect logs, and run tests.

## Guides

- [Full offline mode](guides/offline.md) — export and install an air-gapped
  Linux/amd64 bundle, including the bundled Kubernetes documentation snapshot.
- [HTTP proxy](guides/proxy.md) — configure CK-X containers and the Docker
  daemon for a network that reaches the internet through a proxy.
- [Multisession](guides/multisession.md) — architecture, capacity, operations,
  troubleshooting, and rollback for concurrent sessions.
- [Adding labs](guides/adding-labs.md) — lab files, scripts, grading, MCQ labs,
  and playground labs.
- [Contributing](guides/contributing.md) — contribution rules, testing, and pull
  request expectations.
- [Publishing images](guides/publishing-images.md) — GitHub Actions release
  workflow and the legacy manual build script.

## Reference

- [Architecture](reference/architecture.md) — services, networks, volumes,
  request flow, and provisioning lifecycle.
- [Security model](reference/security.md) — trust boundaries, secrets, and the
  Docker socket proxy.
- [Facilitator service](../facilitator/README.md) — API routes, environment, and
  local development.
- [Multisession E2E tests](../tests/e2e/README.md) — smoke test modes, fault
  cleanup checks, and CI.
- Web UI:
  - [Dashboard (`index.html`)](reference/webapp/index-page.md)
  - [Exam (`exam.html`)](reference/webapp/exam-page.md)
  - [Results (`results.html`)](reference/webapp/results-page.md)

## Legal

- [Privacy Policy](legal/privacy-policy.md)
- [Terms of Service](legal/terms-of-service.md)

## Archive

- [Archived implementation records](archive/README.md) — historical hardening
  design and implementation plan; not current operating documentation.
