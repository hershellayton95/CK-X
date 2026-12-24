# Local development

Run CK-X Simulator locally for development. For a normal install, see
[Deployment](deployment.md).

## Prerequisites

- Linux, macOS, or Windows 10/11 with WSL2.
- Docker Engine/Desktop with the Compose v2 plugin.
- Node.js 22 for facilitator tests and standalone app/facilitator work.
- 4+ CPU cores recommended (2 minimum), 8 GB RAM minimum (16 GB
  recommended), and about 20 GB free disk space.

## Start the full stack

```bash
git clone https://github.com/hershellayton95/CK-X.git
cd CK-X
cp .env.example .env
bash scripts/preflight.sh
./compose-deploy.sh
```

`compose-deploy.sh` runs preflight, builds, starts, waits for health checks, and
prints the URL. The manual equivalent is:

```bash
docker compose up -d --build --wait
```

The stack builds and uses images tagged
`${CKX_REGISTRY:-ghcr.io/hershellayton95}/ck-x-<service>:${SESSION_IMAGE_TAG:-dev}`.
To use published images instead of building locally, set in `.env`:

```dotenv
CKX_REGISTRY=ghcr.io/hershellayton95
SESSION_IMAGE_TAG=latest
```

Then run `docker compose pull && docker compose up -d`. Private packages need
`docker login ghcr.io`; public packages need no login.

See [Architecture](../reference/architecture.md) for the service list, networks,
volumes, and request flow, or read the Compose files directly.

## Access the application

- Web UI: `http://localhost:30080`.
- VNC remote desktop: not directly exposed; the webapp proxies it through nginx.
  Single-environment default password is `bakku-the-wizard`. In multisession
  mode each session gets a random VNC password returned only to its browser.
- SSH jumphost: not directly exposed; reachable through the webapp terminal or
  from inside the stack. Hostnames follow the category: `cka9999`,
  `ckad9999`, `cks9999`, `kcna9999`, `kcsa9999`, `playground9999`,
  `other9999`; in single-environment mode these are all aliases on the
  jumphost (container hostname defaults to `ckad9999`). Username `candidate`;
  password `password` in single-environment mode and random per session in
  multisession mode.

## Standalone services

For local non-Docker work:

```bash
# Web app (static UI + proxy server)
cd app && npm install && npm start

# Facilitator API
cd facilitator && npm install && npm run dev
```

The local facilitator requires Redis (`REDIS_HOST`/`REDIS_PORT`, default
`localhost:6379`), a reachable jumphost, and Docker socket/proxy access when
multisession is enabled. Run it from `facilitator/`: asset paths are resolved
with `process.cwd()`, so starting it from the repository root breaks
`config.json`/`assessment.json` loading. Local non-Docker facilitators also
lack the packaged `assets.tar.gz` that `facilitator/entrypoint.sh` creates at
container start; see [Adding labs](../guides/adding-labs.md) for the asset
layout.

## Development workflow

Rebuild a changed service:

```bash
docker compose up -d --build <service-name>
```

Useful commands:

```bash
docker compose logs -f <service-name>
docker compose exec <service-name> bash
docker compose ps
```

Examples: `docker compose up -d --build facilitator` after lab or backend
changes; `docker compose exec k8s-api-server bash` for the cluster host;
`docker compose exec facilitator bash` for the API container.

## Multisession development

Prerequisites: Docker CLI and Compose plugin available to the facilitator,
access to the host Docker socket through `docker-socket-proxy`, and all images
built or pulled with the same `SESSION_IMAGE_TAG`.

```bash
cp .env.example .env
# set MULTISESSION_ENABLED=true, SESSION_SECRET (>= 32 chars),
# INTERNAL_TOKEN (>= 16 chars); ADMIN_TOKEN is optional
docker compose up -d --build
docker compose logs -f facilitator
```

Inspect live sessions and in-process metrics:

```bash
curl -H "X-Admin-Token: $ADMIN_TOKEN" \
  http://localhost:30080/facilitator/api/v1/sessions
```

Inspect per-session resources:

```bash
docker ps -a --filter label=ckx.managed=true \
  --format '{{.Names}}\t{{.Label "ckx.session"}}\t{{.Status}}'
docker network ls --filter label=ckx.managed=true
docker volume ls --filter label=ckx.managed=true
```

The root Compose file sets `NODE_ENV=prod`, so the facilitator exits at startup
if `SESSION_SECRET`/`INTERNAL_TOKEN` are missing or too short. A local
`npm run dev` facilitator needs Redis, Docker access through the proxy, the k3d
images, and `SESSION_COMPOSE_FILE` (or the repo-relative
`docker-compose.session.yaml`). Defaults are 30 min idle, 8 h hard TTL, and a
60 s sweep; the exam page heartbeats every 5 minutes. See
[Multisession](../guides/multisession.md) for details.

## Tests

Facilitator unit tests use Node's built-in test runner (no extra
dependencies):

```bash
cd facilitator
npm ci
npm test
```

The end-to-end multisession smoke test runs against a live stack; see
[tests/e2e/README.md](../../tests/e2e/README.md) for prerequisites, managed
mode, and fault-cleanup testing.

## Troubleshooting

- Check service logs: `docker compose logs <service-name>`.
- VNC: `docker compose exec remote-desktop ps aux | grep vnc`, then
  `docker compose restart remote-desktop`.
- Cluster: `docker compose exec k8s-api-server kubectl cluster-info`, then
  `docker compose restart k8s-api-server`.
- Resource limits: adjust `deploy.resources` in `docker-compose.yaml` (control
  plane) and `facilitator/docker-compose.session.yaml` (per-session data plane).
- Port, proxy, secret, kernel-module, and offline failures are covered in
  [Deployment troubleshooting](deployment.md#troubleshooting).

## Reference links

- [Architecture](../reference/architecture.md)
- [Security model](../reference/security.md)
- [Adding labs](../guides/adding-labs.md)
- [Multisession](../guides/multisession.md)
- [Offline mode](../guides/offline.md)
- [HTTP proxy](../guides/proxy.md)
