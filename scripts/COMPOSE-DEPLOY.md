# CK-X Simulator Deployment Guide

This guide provides instructions for deploying the CK-X Simulator on different operating systems.

## Prerequisites

- Docker Desktop (Windows/Mac) or Docker Engine with the Compose v2 plugin
- 4GB RAM minimum for a single lab; 12GB+ free for two concurrent multisession
  labs
- 10GB free disk space
- Internet connection
- Port 30080 available
- For multisession: the kernel modules nested k3s needs (`vxlan`,
  `br_netfilter`, `xt_comment`, `xt_multiport`, `xt_addrtype`)

Run `bash scripts/preflight.sh` first. It fails on missing Docker access,
socket permissions, weak production secrets, or missing kernel modules, and
warns about a busy port or low CPU/RAM.

## Quick Install

### Linux & macOS

Open Terminal and run:

```bash
curl -fsSL https://raw.githubusercontent.com/hershellayton95/CK-X/master/scripts/install.sh | bash
```

or, if the current user does not have the permission to run docker commands:

```bash
curl -fsSL https://raw.githubusercontent.com/hershellayton95/CK-X/master/scripts/install.sh | sudo bash
```

### Windows

Open PowerShell as Administrator and run:

```powershell
irm https://raw.githubusercontent.com/hershellayton95/CK-X/master/scripts/install.ps1 | iex
```

The installer prompts for the image version: `latest` (latest published
release), `dev` (latest `master` build), or a specific tag such as `1.1.10`.
For unattended installs, use `bash -s -- --version dev` on Linux/macOS, or set
`$env:CKX_VERSION = "dev"` before running the Windows installer. The chosen
`CKX_REGISTRY` and `SESSION_IMAGE_TAG` are written to `.env`.

## Manual Installation

### By cloning the repository

1. Clone the repository:
   ```bash
   git clone https://github.com/hershellayton95/CK-X.git
   cd CK-X
   ```

2. Run the host checks:
   ```bash
   bash scripts/preflight.sh
   ```

3. Build and start with the deployment helper (waits for health checks and
   prints the URL):
   ```bash
   ./compose-deploy.sh
   ```

   If you already ran preflight and do not want it run again:
   ```bash
   ./compose-deploy.sh --skip-preflight
   ```

   The manual equivalent is `docker compose up -d --build --wait`.

   For an air-gapped Linux/amd64 host, export an offline bundle on a connected
   host and deploy from it with `--offline --bundle <dir>`; the helper verifies
   the bundle, loads host images, and starts with `--no-build --pull never`
   (see [docs/offline.md](../docs/offline.md)):

   ```bash
   ./compose-deploy.sh --offline --bundle /srv/ckx-offline-1.1.10
   ```

### Via Script

If you prefer to install manually or the quick install doesn't work:

1. Download the installation script:
   - Linux/macOS: [install.sh](https://raw.githubusercontent.com/hershellayton95/CK-X/master/scripts/install.sh)
   - Windows: [install.ps1](https://raw.githubusercontent.com/hershellayton95/CK-X/master/scripts/install.ps1)

2. Run the script:
   - Linux/macOS:
     ```bash
     chmod +x install.sh
     ./install.sh
     ```
   - Windows (in PowerShell as Administrator):
     ```powershell
     .\install.ps1
     ```

## Post-Installation

After successful installation, you can access CK-X Simulator at:
```
http://localhost:30080
```

Health checks:

- `http://localhost:30080/health` — full readiness; returns 200 only when Redis
  and Docker both respond, 503 otherwise.
- `http://localhost:30080/nginx-health` — static nginx liveness, independent of
  the facilitator.

In multisession mode, the admin listing requires the admin token:

```bash
curl -H "X-Admin-Token: $ADMIN_TOKEN" \
  http://localhost:30080/facilitator/api/v1/sessions
```

## Managing CK-X Simulator

### Start Services
```bash
docker compose up -d
```

### Stop Services
```bash
docker compose down
```

With multisession enabled, Redis writes AOF data to the `redis-data` volume, so
`down` keeps exam and session state. With multisession disabled, Redis does not
persist: single-environment labs live in the `k8s-api-server` container, so a
stack recreate resets them. To discard every exam/session record in either mode:

```bash
docker compose down -v --remove-orphans
```

### View Logs
```bash
docker compose logs -f
```

### Update
```bash
docker compose pull
docker compose up -d
```

## Troubleshooting

### Common Issues

1. **Port 30080 Already in Use**
   - Check what's using the port:
     - Windows: `netstat -ano | findstr :30080`
     - Linux/Mac: `lsof -i :30080`
   - Stop the conflicting service or change the port in docker-compose.yml

2. **Docker Not Running**
   - Windows/Mac: Start Docker Desktop
   - Linux: `sudo systemctl start docker`

3. **Permission Issues**
   - Windows: Run PowerShell as Administrator
   - Linux: Add user to docker group or use sudo; `bash scripts/preflight.sh`
     reports whether the Docker socket is reachable

4. **Preflight Failures**
   - Missing kernel modules: boot into the installed kernel or install the
     matching `linux-modules-extra` package; nested k3s cannot start without
     them.
   - Weak secrets: set `SESSION_SECRET` (>= 32 chars) and `INTERNAL_TOKEN`
     (>= 16 chars) in `.env` when `MULTISESSION_ENABLED=true`.

5. **Services Not Starting**
   - Check logs: `docker compose logs -f`
   - Check the socket-proxy boundary: `docker compose logs docker-socket-proxy`
     and `docker compose logs facilitator`
   - Ensure sufficient system resources

### Getting Help

If you encounter issues:
1. Check the logs: `docker compose logs -f`
2. Visit our [GitHub Issues](https://github.com/hershellayton95/CK-X/issues)
3. Contact support with logs and system information

## Uninstallation

To completely remove CK-X Simulator:

```bash
# Stop and remove containers, networks, and all state
docker compose down -v --remove-orphans

# Remove downloaded files
cd ..
rm -rf ck-x-simulator
```
