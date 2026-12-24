![Master Kubernetes the Right Way (2)](https://github.com/user-attachments/assets/16edd8d8-5f96-4422-8659-3bb490b77204)

# CK-X Simulator 🚀

A Kubernetes certification practice environment with a realistic exam-like
interface and remote desktop access. CK-X runs locally with Docker Compose and
supports CKA, CKAD, CKS, KCNA, KCSA, and playground labs.

## Features

- **Realistic exam environment** with a browser UI, remote desktop, and
  optional browser terminal.
- **Practice labs** for CKAD, CKA, CKS, KCNA, KCSA, and a question-free
  playground.
- **Grading and review** with script-based verification, MCQ explanations,
  domain breakdowns, answer review, and re-evaluation.
- **Timed exam mode** with countdown warnings, fullscreen, and wake lock.
- **Fast lab startup**: the k3d CLI and k3s/k3d images are baked into the
  cluster image and loaded at container start.
- **Provisioning progress** with `PROVISIONING`, `PREPARING`, and `READY`
  phases reported to the UI.
- **Multisession mode** for 2–5 concurrent candidates, each with an isolated
  cluster, desktop, and terminal.
- **Full offline mode** for air-gapped Linux/amd64 hosts, including a bundled
  static Kubernetes documentation snapshot and offline Pagefind search.
- **Online documentation alongside offline docs** so candidates can still open
  the upstream Kubernetes documentation when a connection is available.

## Quick install

### Linux and macOS

```bash
curl -fsSL https://raw.githubusercontent.com/hershellayton95/CK-X/master/scripts/install.sh | bash
```

### Windows (WSL2 enabled)

```powershell
irm https://raw.githubusercontent.com/hershellayton95/CK-X/master/scripts/install.ps1 | iex
```

The installer prompts for an image version: `latest` (latest published
release), `dev` (latest `master` build), or a specific tag such as `1.1.11`.
For unattended Linux/macOS installs pass `--version <tag>` through
`bash -s --`; on Windows set `$env:CKX_VERSION = "dev"` first. See
[Deployment](docs/getting-started/deployment.md) for prerequisites, manual
installs, upgrades, and troubleshooting.

### Behind an HTTP proxy

The installer accepts `--proxy <url>`, `--http-proxy`, and `--https-proxy` and
writes the settings to `.env`. The Docker daemon also needs its own proxy
configuration for image pulls. See [HTTP proxy](docs/guides/proxy.md).

### Fully offline / air-gapped Linux hosts

Export a bundle on an internet-connected Linux/amd64 host, copy it to the
offline host, then install with no builds, pulls, or CDN downloads:

```bash
# Connected host (matching CK-X checkout)
bash scripts/offline-bundle.sh export \
  --output /srv/ckx-offline-1.1.11 --version 1.1.11

# Air-gapped host
bash scripts/install.sh --offline --bundle /srv/ckx-offline-1.1.11
```

Bundles contain host/cluster/jumphost/workload images, a read-only local
registry, cached manifests and Helm charts, offline Compose overrides, and the
Kubernetes documentation snapshot. See [Full offline mode](docs/guides/offline.md)
for bundle contents, export options, updates, and troubleshooting.

### From a checkout

```bash
git clone https://github.com/hershellayton95/CK-X.git
cd CK-X
cp .env.example .env
bash scripts/preflight.sh
./compose-deploy.sh
```

`compose-deploy.sh` runs preflight, builds, waits for health, and prints
`http://localhost:30080`. Pass `--skip-preflight` if you already ran the checks.
The manual equivalent is:

```bash
docker compose up -d --build --wait
```

For an offline bundle, use `./compose-deploy.sh --offline --bundle <dir>`. Only
nginx is published to the host, at `http://localhost:30080`; readiness is
`http://localhost:30080/health` (Redis and Docker must both answer), while
`/nginx-health` is static nginx liveness.

## Multisession mode

By default the stack runs one lab environment. To run 2–5 candidates
concurrently with isolated data planes, copy `.env.example` to `.env`, set
stable `SESSION_SECRET` (at least 32 characters) and `INTERNAL_TOKEN` (at least
16 characters), set `MULTISESSION_ENABLED=true`, then rebuild:

```bash
docker compose up -d --build
```

Each browser gets a signed `ckx_session` cookie; each session owns one exam and
one Compose project (`ckx-<session-id>`) with its own cluster host, jumphost,
desktop, and terminal. The facilitator reaches Docker through a restricted
socket proxy, not a host socket mount. Plan roughly 5 GB RAM and 2.5 CPU per
session, keep `MAX_SESSIONS` within the host budget, and see
[Multisession](docs/guides/multisession.md) for operations, capacity, and
rollback. The trust model is in [Security model](docs/reference/security.md).

## Documentation

Full index: [docs/README.md](docs/README.md).

- **Getting started**
  - [Deployment](docs/getting-started/deployment.md)
  - [Local development](docs/getting-started/local-development.md)
- **Guides**
  - [Full offline mode](docs/guides/offline.md)
  - [HTTP proxy](docs/guides/proxy.md)
  - [Multisession](docs/guides/multisession.md)
  - [Adding labs](docs/guides/adding-labs.md)
  - [Contributing](docs/guides/contributing.md)
  - [Publishing images](docs/guides/publishing-images.md)
- **Reference**
  - [Architecture](docs/reference/architecture.md)
  - [Security model](docs/reference/security.md)
  - [Facilitator API](facilitator/README.md)
  - Web UI: [dashboard](docs/reference/webapp/index-page.md),
    [exam](docs/reference/webapp/exam-page.md),
    [results and answers](docs/reference/webapp/results-page.md)
  - [Multisession E2E tests](tests/e2e/README.md)
- **Legal**
  - [Privacy Policy](docs/legal/privacy-policy.md)
  - [Terms of Service](docs/legal/terms-of-service.md)
- **Archive**
  - [Historical hardening records](docs/archive/README.md)

## Testing

Facilitator unit tests use Node's built-in test runner (no extra dependencies):

```bash
cd facilitator
npm test
```

For a running stack, use `/health` for full readiness and `/nginx-health` for
static liveness. The multisession admin listing requires the admin token:

```bash
curl http://localhost:30080/health
curl -H "X-Admin-Token: $ADMIN_TOKEN" \
  http://localhost:30080/facilitator/api/v1/sessions
```

End-to-end verification exercises real labs, session isolation, SSE progress,
grading, restart persistence, and cleanup:

```bash
bash tests/e2e/multisession-smoke.sh
E2E_MANAGE_STACK=1 E2E_BUILD=1 bash tests/e2e/multisession-smoke.sh
```

See [tests/e2e/README.md](tests/e2e/README.md) for prerequisites and fault
cleanup checks.

## Community and support

- Join the [Discord community](https://discord.gg/6FPQMXNgG9).
- Use GitHub issues for bug reports and feature or lab proposals.
- Read [Contributing](docs/guides/contributing.md) before opening a pull
  request.

## Adding new labs

See the [Adding labs guide](docs/guides/adding-labs.md) for the lab format,
setup and validation scripts, MCQ and playground variants, and
multisession-compatibility rules.

## Disclaimer

CK-X is an independent tool, not affiliated with CNCF, the Linux Foundation, or
PSI. It does not guarantee exam success. Read the
[Privacy Policy](docs/legal/privacy-policy.md) and
[Terms of Service](docs/legal/terms-of-service.md) for data handling and usage
limitations.

## Acknowledgments

- [DIND](https://www.docker.com/)
- [K3D](https://k3d.io/stable/)
- [Node](https://nodejs.org/en)
- [Nginx](https://nginx.org/)
- [ConSol-Vnc](https://github.com/ConSol/docker-headless-vnc-container/)

## License

This project is licensed under the Business Source License 1.1 (BSL 1.1).
Personal, educational, research, and non-production use is allowed;
commercial/production usage and SaaS monetization require a separate commercial
license from Sailor.sh. See the `LICENSE` file for full terms.
