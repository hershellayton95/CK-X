# Running CK-X behind an HTTP proxy

> **Offline deployments do not use proxies.** With `CKX_OFFLINE=true` the
> offline Compose overrides clear HTTP(S) proxy variables and all traffic stays
> on local container networks and the read-only bundle registry. See
> [offline.md](offline.md) instead of this guide for air-gapped installs.

CK-X needs internet access for two separate paths:

1. **Image pulls and builds** — the Docker daemon downloads base images and
   registries during `docker compose pull` / `docker compose build`.
2. **Container runtime** — CK-X containers and the candidate desktop/terminal
   may need outbound HTTP(S) access.

A proxy configured only in your shell is not enough for either path. Configure
the Docker daemon for image pulls, and CK-X for builds and containers.

## CK-X proxy variables

Set these in `.env` (or export them before running `compose-deploy.sh`):

```dotenv
HTTP_PROXY=http://proxy.example:3128
HTTPS_PROXY=http://proxy.example:3128
CKX_NO_PROXY=localhost,127.0.0.1,::1,redis,facilitator,webapp,nginx,jumphost,k8s-api-server,r500.gateway,remote-terminal,remote-desktop,docker-socket-proxy,ckx-facilitator,host.docker.internal,gateway.docker.internal,.local
```

| Variable | Purpose |
| --- | --- |
| `HTTP_PROXY` | Proxy for plain HTTP. Use the same URL as HTTPS if your proxy handles both. |
| `HTTPS_PROXY` | Proxy for HTTPS, including registry and package downloads. |
| `CKX_NO_PROXY` | Bypass list passed to builds and containers as `NO_PROXY` / `no_proxy`. |

Keep the in-stack hostnames in `CKX_NO_PROXY`. The facilitator runs the Docker
CLI against `docker-socket-proxy`, and SSH/kubectl use service names such as
`jumphost` and `k8s-api-server`; routing those through the proxy breaks session
provisioning. Append any corporate or lab-internal domains you need:

```dotenv
CKX_NO_PROXY=localhost,127.0.0.1,::1,redis,facilitator,webapp,nginx,jumphost,k8s-api-server,r500.gateway,remote-terminal,remote-desktop,docker-socket-proxy,ckx-facilitator,host.docker.internal,gateway.docker.internal,.local,.corp.example
```

`CKX_NO_PROXY` is used instead of the host `NO_PROXY` so a host-wide value such
as `localhost,127.0.0.1` cannot accidentally override the in-stack bypass list.
The installer accepts `--no-proxy <list>` and merges the required defaults.

Credentials in a proxy URL must be URL-encoded:

```dotenv
HTTP_PROXY=http://user:p%40ssword@proxy.example:3128
HTTPS_PROXY=http://user:p%40ssword@proxy.example:3128
```

The values are stored in `.env` (mode `600` when written by the installer) and
are visible in `docker inspect` for containers. Do not commit `.env`.

## Configure the Docker daemon

`docker compose pull` is performed by the daemon, not by the Compose client.
Configure the daemon proxy separately.

### Linux (systemd)

Create a drop-in and restart Docker:

```bash
sudo mkdir -p /etc/systemd/system/docker.service.d
sudo tee /etc/systemd/system/docker.service.d/http-proxy.conf >/dev/null <<'EOF'
[Service]
Environment="HTTP_PROXY=http://proxy.example:3128"
Environment="HTTPS_PROXY=http://proxy.example:3128"
Environment="NO_PROXY=localhost,127.0.0.1,::1"
EOF
sudo systemctl daemon-reload
sudo systemctl restart docker
```

If your proxy uses a private CA for TLS inspection, add that CA to the host
trust store before restarting Docker.

### Docker Desktop (macOS/Windows)

Open **Settings → Resources → Proxies**, enable manual proxy configuration, and
enter the HTTP and HTTPS proxy URLs. Apply and restart Docker Desktop.

### Verify the daemon proxy

```bash
docker info --format '{{.HttpProxy}} {{.HttpsProxy}}'
```

Values must be non-empty when the host has no direct internet access. Avoid
printing proxy credentials in shared logs.

## Installer

`scripts/install.sh` exports proxy settings for its own download/pull steps and
writes them to `.env`:

```bash
HTTP_PROXY=http://proxy.example:3128 HTTPS_PROXY=http://proxy.example:3128 \
  curl -fsSL https://raw.githubusercontent.com/hershellayton95/CK-X/master/scripts/install.sh \
  | bash -s -- --version dev --proxy http://proxy.example:3128
```

Export the proxy for the bootstrap `curl` too, since it downloads the installer
before the installer starts. The `--proxy` flag is then used by the installer
and recorded in `.env`. The installer also reads `HTTP_PROXY`, `HTTPS_PROXY`,
and `CKX_NO_PROXY` (or lowercase `http_proxy` / `https_proxy`) from the
environment. `scripts/install.ps1` reads the same variables and accepts
`-HttpProxy`, `-HttpsProxy`, and `-NoProxy` parameters.

## How the values reach builds and containers

- Every `build:` service receives the proxy as Docker build args, so `apk`,
  `apt-get`, `npm ci`, `curl`, and `skopeo` use it during image builds.
- The webapp, facilitator, jumphost, remote desktop, remote terminal, and
  k8s-api-server receive the proxy at runtime.
- Per-session stacks inherit the values because the facilitator forwards its
  environment into `facilitator/docker-compose.session.yaml`.
- SSH sessions do not inherit container environment. The jumphost,
  k8s-api-server, remote-terminal, and remote-desktop entrypoints persist the
  proxy settings in `/etc/ckx-proxy-env` and expose them to login shells via
  `/etc/profile.d`; `prepare-exam-env` and the cluster scripts source the same
  file.
- The k8s-api-server passes the proxy settings to its k3d node containers, so
  containerd can pull images used by exam questions. Cluster-local ranges
  (`localhost`, `.svc`, `.cluster.local`, and RFC1918 networks) are added to
  the node bypass list automatically.
- The remote desktop rewrites Firefox's enterprise policy at startup to use
  the configured manual proxy and bypass list. If the proxy requires
  authentication, Firefox prompts the candidate on first use.
- Redis, nginx, and the Docker socket proxy do not make outbound requests and
  are not given proxy variables.

Rebuild the images after changing the proxy support code itself. Changing
proxy values only requires recreating the containers:

```bash
docker compose up -d --force-recreate
```

In multisession mode, existing sessions keep the proxy values they were
created with; new sessions pick up the updated `.env`.

## Verify

```bash
# Compose interpolation: should show the proxy values and in-stack bypass list
docker compose config | grep -A8 'environment:'

# Build and pull through the proxy
docker compose build
docker compose pull

# Start and check readiness
docker compose up -d --wait
curl -fsS http://localhost:30080/health
```

## Troubleshooting

- **`docker compose pull` cannot resolve registry** — the daemon proxy is not
  configured. Repeat the Docker daemon steps and verify with `docker info`.
- **Session creation fails or `/health` is unhealthy** — `CKX_NO_PROXY` is
  missing `docker-socket-proxy` or other in-stack names, so the Docker CLI or
  SSH traffic is being sent to the proxy.
- **Containers can reach the proxy but not the internet** — confirm
  `HTTP_PROXY`/`HTTPS_PROXY` are in `.env`, then recreate containers with
  `docker compose up -d --force-recreate`.
- **`407 Proxy Authentication Required`** — encode credentials in the proxy URL
  and make sure the daemon proxy has the same credentials.
- **TLS certificate errors** — a TLS-intercepting proxy is in use; install its
  CA certificate in the host and container trust stores, or exempt the registry
  and package hosts from interception.
