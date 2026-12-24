
![Master Kubernetes the Right Way (2)](https://github.com/user-attachments/assets/16edd8d8-5f96-4422-8659-3bb490b77204)

# CK-X Simulator 🚀


A powerful Kubernetes certification practice environment that provides a realistic exam-like experience for Kubernetes exam preparation.

## Major Features

- **Realistic exam environment** with web-based interface and remote desktop support
- Comprehensive practice labs for **CKAD, CKA, CKS**, and other Kubernetes certifications
- **Smart evaluation system** with real-time solution verification
- **Docker-based deployment** for easy setup and consistent environment
- **Fast lab startup**: the k3d CLI and the k3s/k3d images are baked into the
  cluster image and loaded at container start, so new clusters do not wait on
  registry pulls
- **Full offline mode**: run on air-gapped Linux/amd64 hosts from an exported
  bundle with no builds, pulls, or CDN downloads ([docs/offline.md](docs/offline.md))
- **Multisession mode** for 2–5 concurrent candidates, each with an isolated
  cluster, desktop, and terminal
- **Provisioning progress**: the UI reports `PROVISIONING` (session containers),
  `PREPARING` (cluster and lab setup), and `READY`
- **Timed exam mode** with real exam-like conditions and countdown timer 


## 

Watch live demo video showcasing the CK-X Simulator in action:

[![CK-X Simulator Demo](https://img.youtube.com/vi/EQVGhF8x7R4/0.jpg)](https://www.youtube.com/watch?v=EQVGhF8x7R4)

## Installation

#### Linux & macOS
```bash
curl -fsSL https://raw.githubusercontent.com/hershellayton95/CK-X/master/scripts/install.sh | bash
```

#### Windows ( make sure WSL2 is enabled in the docker desktop )
```powershell
irm  https://raw.githubusercontent.com/hershellayton95/CK-X/master/scripts/install.ps1 | iex
```

The installer prompts for the container image version: `latest` (latest published release), `dev` (latest `master` build), or a specific tag such as `1.1.10`. For unattended Linux/macOS installs, pass `--version <tag>` through `bash -s --` (for example `... | bash -s -- --version dev`); on Windows set `$env:CKX_VERSION = "dev"` first.

If the host reaches the internet only through an HTTP proxy, see
[docs/proxy.md](docs/proxy.md). The installer accepts `--proxy <url>` (or
`--http-proxy` / `--https-proxy`) and writes the settings to `.env`; the Docker
daemon needs its own proxy configuration for image pulls.

#### Fully offline / air-gapped Linux hosts

Export a self-contained bundle on an internet-connected Linux/amd64 host, copy
it to the offline host, then install without any network access:

```bash
# On the connected host (matching CK-X checkout)
bash scripts/offline-bundle.sh export --output /srv/ckx-offline-1.1.10 --version 1.1.10

# On the air-gapped host
bash scripts/install.sh --offline --bundle /srv/ckx-offline-1.1.10
```

Offline mode vendors browser assets, bundles a static Kubernetes documentation
snapshot served locally, preloads host/cluster/jumphost/workload images and a
read-only local registry, caches manifests and Helm charts, and uses offline
Compose overrides with `--no-build --pull never`. See
[docs/offline.md](docs/offline.md) for bundle contents, export options,
manual Compose usage, updates, and troubleshooting.

### Manual Installation
For detailed installation instructions, please refer to our [Deployment Guide](scripts/COMPOSE-DEPLOY.md).

Before the first deploy, run the host preflight (Docker access, socket, kernel
modules, and production secrets); see [docs/security.md](docs/security.md) for
the threat model:

```bash
bash scripts/preflight.sh
```

Then build and start. The helper runs preflight, `docker compose build`, waits for
health checks, and prints the URL; `--skip-preflight` is available if you
already ran it. For an offline bundle, pass `--offline --bundle <dir>` (see
[docs/offline.md](docs/offline.md)):

```bash
./compose-deploy.sh
./compose-deploy.sh --offline --bundle /srv/ckx-offline-1.1.10
```

Manual equivalent:

```bash
docker compose up -d --build --wait
```

### Multisession Mode

By default the stack runs one lab environment. To run 2–5 candidates
concurrently, each with an isolated Kubernetes cluster, desktop, and terminal:

```bash
cp .env.example .env
# set stable SESSION_SECRET and INTERNAL_TOKEN (openssl rand -hex 32)
# then set MULTISESSION_ENABLED=true in .env
docker compose up -d --build
```

Every browser gets a signed `ckx_session` cookie. The facilitator creates one
Compose project per session (`ckx-<session-id>`) containing that session's
cluster host, jumphost, desktop, and terminal. A session owns exactly one exam;
exam, results, and answers requests are rejected for any other session.

The exam status moves through `PROVISIONING` (session containers starting),
`PREPARING` (cluster creation and lab setup scripts), and `READY`. The dashboard
resumes an active session after a refresh and exposes a terminate action. Only
nginx is published, at `http://localhost:30080`.

Budget roughly 5 GB RAM and 2.5 CPU per session, set `MAX_SESSIONS` to match the
host, and see [docs/multisession.md](docs/multisession.md) for prerequisites,
capacity, operations, troubleshooting, and rollback. Multisession needs the
k3s netfilter kernel modules and stable `SESSION_SECRET`/`INTERNAL_TOKEN`;
production refuses to start without them. The facilitator reaches Docker
through a restricted socket proxy, not a host socket mount; see
[docs/security.md](docs/security.md).

## Testing

Facilitator unit tests use Node's built-in test runner (no extra dependencies):

```bash
cd facilitator
npm test
```

For a running stack, `/health` is full readiness (Redis and Docker must both
answer) and `/nginx-health` is static nginx liveness. The multisession admin
listing requires the admin token:

```bash
curl http://localhost:30080/health
curl -H "X-Admin-Token: $ADMIN_TOKEN" \
  http://localhost:30080/facilitator/api/v1/sessions
```

End-to-end verification means starting a real lab and exercising setup,
questions, evaluation, and cleanup. The in-repo harness does that against a
running stack (or an exclusive managed stack) and verifies two concurrent labs,
session isolation, the socket-proxy boundary, SSE progress, grading, restart
persistence, and cleanup:

```bash
bash tests/e2e/multisession-smoke.sh
E2E_MANAGE_STACK=1 E2E_BUILD=1 bash tests/e2e/multisession-smoke.sh
```

See [tests/e2e/README.md](tests/e2e/README.md) for prerequisites and fault
cleanup. In multisession mode, confirm each lab gets its own `ckx-<session-id>-*`
containers, cluster, and kubeconfig; see
[docs/multisession.md](docs/multisession.md).

## Community & Support

- Join our [Discord Community](https://discord.gg/6FPQMXNgG9) for discussions and support
- Feature requests and pull requests are welcome

## Adding New Labs

Check our [Lab Creation Guide](docs/how-to-add-new-labs.md) for instructions on adding new labs.

## Contributing

We welcome contributions! Whether you want to:
- Add new practice labs
- Improve existing features
- Fix bugs
- Enhance documentation


## Disclaimer

CK-X is an independent tool, not affiliated with CNCF, Linux Foundation, or PSI. We do not guarantee exam success. Please read our [Privacy Policy](docs/PRIVACY_POLICY.md) and [Terms of Service](docs/TERMS_OF_SERVICE.md) for more details about data collection, usage, and limitations.

## Acknowledgments

- [DIND](https://www.docker.com/)
- [K3D](https://k3d.io/stable/)
- [Node](https://nodejs.org/en)
- [Nginx](https://nginx.org/)
- [ConSol-Vnc](https://github.com/ConSol/docker-headless-vnc-container/)

## License

This project is licensed under the Business Source License 1.1 (BSL 1.1). Personal, educational, research, and non-production use is allowed, but commercial/production usage and SaaS monetization require a separate commercial license from Sailor.sh. See the `LICENSE` file for full terms.
