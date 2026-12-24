# Deployment

Deploy CK-X Simulator on a host with Docker Engine or Docker Desktop and the
Compose v2 plugin. Only nginx is published, at `http://localhost:30080`.

## Prerequisites

- Docker Engine/Desktop with Compose v2 and permission to use the Docker socket.
- Linux/amd64 images; for air-gapped hosts follow
  [Full offline mode](../guides/offline.md).
- Port `30080` available.
- About 4 GB RAM for one lab, or 12 GB+ for two concurrent multisession labs;
  plan on roughly 5 GB RAM and 2.5 CPU per multisession session.
- For nested k3s clusters, the host kernel modules `vxlan`, `br_netfilter`,
  `xt_comment`, `xt_multiport`, and `xt_addrtype`.
- Set stable production secrets in `.env` when enabling multisession:
  `SESSION_SECRET` (at least 32 characters) and `INTERNAL_TOKEN` (at least 16
  characters).

Run the host preflight before deploying:

```bash
bash scripts/preflight.sh
```

Preflight fails on missing Docker access, socket permissions, weak production
secrets, or missing kernel modules, and warns about a busy port or low
CPU/RAM. See the [security model](../reference/security.md) for the Docker
socket-proxy boundary and why the host must be trusted and dedicated.

## Quick install

The installer prompts for an image version: `latest` (latest published
release), `dev` (latest `master` build), or a specific tag such as `1.1.11`.

### Linux and macOS

```bash
curl -fsSL https://raw.githubusercontent.com/hershellayton95/CK-X/master/scripts/install.sh | bash
```

If the current user cannot run Docker commands, use `sudo bash`. For
unattended installs, pass options through `bash -s --`:

```bash
curl -fsSL https://raw.githubusercontent.com/hershellayton95/CK-X/master/scripts/install.sh \
  | bash -s -- --version dev
```

### Windows (WSL2 enabled)

Run PowerShell as Administrator:

```powershell
irm https://raw.githubusercontent.com/hershellayton95/CK-X/master/scripts/install.ps1 | iex
```

Set `$env:CKX_VERSION = "dev"` before running for an unattended version choice.
Offline mode is Linux/amd64 only; the PowerShell installer rejects it.

### Behind an HTTP proxy

If the host reaches the internet only through an HTTP(S) proxy, configure both
the CK-X installer variables and the Docker daemon proxy. Pass `--proxy <url>`,
`--http-proxy`, or `--https-proxy` to `install.sh` (or `-HttpProxy` /
`-HttpsProxy` to `install.ps1`); see [HTTP proxy](../guides/proxy.md) for the
daemon configuration and bypass list.

### Offline / air-gapped Linux hosts

Export a bundle on a connected Linux/amd64 host, copy it to the air-gapped
host, then install:

```bash
# Connected host
bash scripts/offline-bundle.sh export \
  --output /srv/ckx-offline-1.1.11 --version 1.1.11

# Air-gapped host
bash scripts/install.sh --offline --bundle /srv/ckx-offline-1.1.11
```

See [Full offline mode](../guides/offline.md) for bundle contents, verification,
updates, and troubleshooting.

## Manual install from a checkout

```bash
git clone https://github.com/hershellayton95/CK-X.git
cd CK-X
cp .env.example .env   # edit secrets/settings as needed
bash scripts/preflight.sh
./compose-deploy.sh
```

`compose-deploy.sh` runs preflight, builds the stack, waits for health checks,
prints the URL, and opens a browser only when a desktop session is available.
Pass `--skip-preflight` only if you already ran the checks.

The manual Compose equivalent is:

```bash
docker compose up -d --build --wait
```

For an offline bundle from a checkout:

```bash
./compose-deploy.sh --offline --bundle /srv/ckx-offline-1.1.11
```

or manually:

```bash
export CKX_OFFLINE=true
export CKX_OFFLINE_HOST_DIR=$(cd /srv/ckx-offline-1.1.11 && pwd)
export CKX_OFFLINE_REGISTRY=offline-registry:5000
export CKX_REGISTRY=ghcr.io/hershellayton95
export SESSION_IMAGE_TAG=1.1.11
docker load -i "$CKX_OFFLINE_HOST_DIR/images/host-images.tar"
docker compose -f docker-compose.yaml -f docker-compose.offline.yaml \
  up -d --wait --no-build --pull never
```

## Post-install checks

Open `http://localhost:30080`.

- `GET http://localhost:30080/health` is full readiness: it proxies the
  facilitator health endpoint and returns `200` only when Redis and Docker both
  respond (`503` otherwise).
- `GET http://localhost:30080/nginx-health` is static nginx liveness,
  independent of the facilitator.
- In multisession mode, list live sessions with the admin token:

  ```bash
  curl -H "X-Admin-Token: $ADMIN_TOKEN" \
    http://localhost:30080/facilitator/api/v1/sessions
  ```

Images are tagged `${CKX_REGISTRY:-ghcr.io/hershellayton95}/ck-x-<service>:${SESSION_IMAGE_TAG:-dev}`.
Published images live at `ghcr.io/hershellayton95`; set `CKX_REGISTRY=ckx` for
local-only tags. The publish workflow is documented in
[Publishing images](../guides/publishing-images.md).

## Managing the stack

Use the same Compose file selection as deployment; add
`-f docker-compose.offline.yaml` for an offline stack.

```bash
docker compose up -d                 # start without rebuilding
docker compose down                  # stop and remove containers/networks; keep volumes
docker compose down -v --remove-orphans  # clean reset: also remove Redis/kube state
docker compose logs -f               # follow logs (add a service name to narrow)
docker compose pull && docker compose up -d  # online update
```

With multisession enabled, Redis writes AOF data to the `redis-data` volume, so
`docker compose down` keeps exam and session state and `down -v` deletes it.
With multisession disabled, Redis is ephemeral by design: single-environment
labs live in the `k8s-api-server` container, so recreating the stack starts
fresh.

## Troubleshooting

- **Port 30080 in use** — find and stop the conflicting process (Linux/macOS:
  `lsof -i :30080`; Windows: `netstat -ano | findstr :30080`) or change the
  published port in `docker-compose.yaml`.
- **Docker not running / permission errors** — start Docker and rerun
  `bash scripts/preflight.sh`; on Linux add the user to the `docker` group or
  use sudo.
- **Preflight failures** — boot into the installed kernel or install matching
  `linux-modules-extra` for missing kernel modules; set `SESSION_SECRET` and
  `INTERNAL_TOKEN` for multisession.
- **Services not starting** — inspect `docker compose logs -f`, the
  `docker-socket-proxy` logs, and available host resources.
- **Multisession-specific issues** — see
  [Multisession troubleshooting](../guides/multisession.md#troubleshooting).
- **Offline bundle issues** — see
  [Offline troubleshooting](../guides/offline.md#troubleshooting).

For bugs or questions, open an issue at
<https://github.com/hershellayton95/CK-X/issues>.

## Uninstall

From the project directory:

```bash
docker compose down -v --remove-orphans
```

Then remove the deployment directory (`ck-x-simulator` for installer-based
installs, or your checkout). For an image cleanup, remove the local CK-X images
referenced in `.env`; add `--rmi all` to `docker compose down` to remove images
used by the stack.

## Related documentation

- [Local development](local-development.md)
- [Architecture](../reference/architecture.md)
- [Full offline mode](../guides/offline.md)
- [HTTP proxy](../guides/proxy.md)
- [Multisession](../guides/multisession.md)
