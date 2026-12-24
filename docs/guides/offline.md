# Full offline mode

CK-X can run on an air-gapped Linux host from a self-contained **offline
bundle**: preloaded Docker images, a read-only local registry, cached
Kubernetes manifests, Helm chart indexes and charts, a static Kubernetes
documentation snapshot, vendored browser assets, and offline Compose overrides.
In offline mode CK-X performs no image builds, no registry pulls, and no CDN or
package downloads.

> **Scope:** offline bundles target **Linux/amd64** hosts whose architecture
> matches the published CK-X images. The PowerShell installer rejects offline
> mode; use a Linux host or a WSL2 Linux distribution with Docker Engine.

## What is in a bundle

```
<offline-bundle>/
  manifest.json                         # ckxVersion, registry, counts, caches
  SHA256SUMS                            # checksums for every file in the bundle
  images/
    host-images.tar                     # CK-X services + redis/registry/proxy
    cluster-images.tar                  # k3d + both k3s versions + system images
    jumphost-images.tar                 # candidate docker/JUMPHOST lab images
    workloads-images.tar                # Bitnami/JetStack/Gateway/network lab images
  registry/                             # pre-populated registry:2 filestore
  manifests/
    metrics-server-components.yaml
    gateway-api-v0.8.0-standard-install.yaml
    gateway-api-v1.2.1-standard-install.yaml
    docker-nginx-1.21.0-manifest.json
  docs-site/                            # static kubernetes.io/docs snapshot
    docs/home/index.html
    docs/...                            # linked documentation pages
    scss/ js/ images/ icons/ ...        # page assets
  helm/
    index.yaml                          # Bitnami index (nginx, redis)
    jetstack-index.yaml                 # JetStack index (cert-manager)
    charts/
      nginx-25.2.22.tgz
      redis-28.3.20.tgz
      cert-manager-v1.22.0.tgz
      nginx-gateway-fabric-1.6.0.tgz
  bin/
    helm                                # offline Helm wrapper
    docker                              # offline Docker manifest wrapper
    docker-compose-linux-x86_64         # legacy docker-compose 1.29.2
  compose/
    docker-compose.yaml
    docker-compose.offline.yaml
    docker-compose.session.yaml
    docker-compose.session.offline.yaml
```

The bundle layout is consumed read-only at `/opt/ckx-offline` inside the
facilitator, jumphost, and k8s-api-server containers; nginx mounts `docs-site/`
read-only under `/opt/ckx-offline/docs-site` to serve the documentation
snapshot at `/docs-site/`. Keep the **absolute host path** of the bundle in
place while CK-X runs: the root Compose override bind mounts the bundle and the
local registry serves directly from `registry/`.

## Build a bundle (connected host)

Requirements on the export host:

- Linux/amd64 with Docker Engine and the Compose v2 plugin
- `bash`, `curl`, `sha256sum`, `tar`, `python3`
- Helm 3 (or `curl` access to download Helm into a temporary directory)
- outbound access to GHCR, Docker Hub, Quay, GitHub releases, the chart
  repositories, and `kubernetes.io` (or a local mirror/cache)

From a checkout of the matching CK-X revision:

```bash
# Export the version you intend to run. The default version is `latest`.
bash scripts/offline-bundle.sh export \
  --output /srv/ckx-offline-1.1.11 \
  --version 1.1.11 \
  --registry ghcr.io/hershellayton95
```

Options:

| Option | Meaning |
| --- | --- |
| `--output <dir>` | Empty destination directory for the bundle. |
| `--version <tag>` | CK-X image tag to bundle (default `latest`). |
| `--registry <prefix>` | Image registry/namespace prefix (default `ghcr.io/hershellayton95`). Stored in `manifest.json`. |
| `--charts-dir <dir>` | Reuse already-downloaded chart `.tgz` files instead of fetching them. |
| `--docs-dir <dir>` | Reuse an already-mirrored `kubernetes.io` documentation root (must contain `docs/home/index.html`) instead of downloading it. |
| `--skip-pull` | Do not pull missing images; fail if any required image is absent from the local Docker daemon. Normally export reuses images already present locally and only pulls missing ones. Useful after pre-pulling through a mirror or when Docker Hub rate-limits anonymous pulls. |

Export details:

- The script pulls all host, cluster, jumphost, and workload images, saves them
  as four `docker save` archives, and populates `registry/` by running a
  temporary local `registry:2`, tagging each image to its mirror-relative
  repository path, and pushing it. The temporary registry publishes only on
  `127.0.0.1:${CKX_OFFLINE_EXPORT_REGISTRY_PORT:-5055}` and is removed when
  export finishes. Images referenced by the cached Kubernetes manifests (for
  example metrics-server and Gateway API admission/webhook images) are added
  to the workload image set automatically.
- Docker Hub official images are stored as `library/<name>`; Hub user images
  as `<org>/<name>`; non-Hub images keep `<registry>/<path>` (for example
  `quay.io/jetstack/cert-manager-controller`). The script fails on repository
  path collisions.
- Both k3s images (`v1.31.5-k3s1` and `v1.30.6-k3s1`) and their system images
  are bundled so labs can pin either version.
- Some intentionally invalid or unavailable tags are skipped rather than
  bundled.
- Images already present in the local Docker daemon are reused, including
  non-CK-X images from a previously imported bundle; only missing images are
  pulled.
- If Docker Hub returns `toomanyrequests`, authenticate `docker login` on the
  export host or wait for the rate-limit window, then rerun. Alternatively
  pre-pull with your own mirror/credentials and export with `--skip-pull`.
- The Kubernetes documentation snapshot is a mirror of the English `/docs/`
  pages listed in `https://kubernetes.io/en/sitemap.xml` plus their local
  assets (`scss/`, `js/`, images, icons, fonts, and referenced example files).
  A Python helper handles concurrent downloads, rewrites internal links to
  `/docs-site/...`, vendors pinned browser dependencies under
  `assets/vendor/` (jQuery, KaTeX, Mermaid, iframe-resizer), and strips
  analytics script tags so pages make no external CDN requests. It also mirrors
  the English Pagefind index so the docs search box works offline with results
  filtered to `/docs/` pages, and `manifest.json` records the entry URL and
  page count.
- `manifest.json` records `ckxVersion` and `registry`; the offline installer
  reads both to write `.env` and validate `--version`.

Verify a bundle (and after copying it to the air-gapped host):

```bash
bash scripts/offline-bundle.sh verify --bundle /srv/ckx-offline-1.1.11
```

`verify` checks required paths, executable wrapper binaries, and
`SHA256SUMS`. `import --bundle <dir> [--set host|cluster|jumphost|workloads]...`
loads selected image archives into the local Docker daemon (for example when
repairing a host image); `install.sh` and `compose-deploy.sh` load host images
automatically. Other image sets are loaded **inside** their containers from
the mounted bundle.

## Install offline

Copy the bundle directory and this repository (or at least `scripts/` and the
Compose files) to the air-gapped host, then run:

```bash
# From the CK-X checkout
bash scripts/install.sh --offline --bundle /srv/ckx-offline-1.1.11
```

What the installer does in offline mode:

1. Verifies the bundle paths, executable wrappers, and checksums.
2. Reads `ckxVersion` and `registry` from `manifest.json`, validates the version,
   and refuses an explicit `--version` that does not match the bundle.
3. Clears proxy variables for the offline run and writes `.env` with
   `CKX_OFFLINE=true`, `CKX_OFFLINE_HOST_DIR=<absolute bundle path>`,
   `CKX_OFFLINE_REGISTRY=offline-registry:5000`,
   `COMPOSE_FILE=docker-compose.yml:docker-compose.offline.yml`,
   `CKX_REGISTRY`, and `SESSION_IMAGE_TAG`.
4. Copies the bundled Compose files into `ck-x-simulator/` as
   `docker-compose.yml` and `docker-compose.offline.yml`.
5. Loads `images/host-images.tar` into the host Docker daemon.
6. Starts with `docker compose up -d --remove-orphans --no-build --pull never`.
7. Waits for health, prints the URL, and leaves no network download steps.

The equivalent manual deployment from a checkout is:

```bash
bash scripts/preflight.sh
export CKX_OFFLINE=true
export CKX_OFFLINE_HOST_DIR=$(cd /srv/ckx-offline-1.1.11 && pwd)
export CKX_OFFLINE_REGISTRY=offline-registry:5000
export CKX_REGISTRY=ghcr.io/hershellayton95
export SESSION_IMAGE_TAG=1.1.11
docker load -i "$CKX_OFFLINE_HOST_DIR/images/host-images.tar"
docker compose -f docker-compose.yaml -f docker-compose.offline.yaml \
  up -d --wait --no-build --pull never
```

Or use the deploy helper, which runs preflight, verifies the bundle, clears
proxy environment variables, loads host images, and skips `build`/`pull`:

```bash
./compose-deploy.sh --offline --bundle /srv/ckx-offline-1.1.11
```

`bash scripts/preflight.sh` in offline mode additionally checks that
`CKX_OFFLINE_HOST_DIR` is an existing absolute directory, verifies the bundle,
and warns on non-`Linux/amd64` hosts and residual HTTP(S) proxy variables.

## Runtime wiring

- **Root stack (`docker-compose.offline.yaml`)**
  - Adds `offline-registry`: a `registry:2` service backed by the bundle's
    `registry/` directory mounted read-only. It has no published host port and
    joins the `ckx-offline-registry` network. It exposes an internal alias
    `offline-registry`.
  - Mounts the bundle read-only at `/opt/ckx-offline` in `facilitator`,
    `jumphost`, and `k8s-api-server`; mounts `docs-site/` into `nginx` and sets
    `CKX_DOCS_URL=/docs-site/docs/home/` on `webapp` (and
    `http://nginx/docs-site/docs/home/` on `remote-desktop`).
  - Clears proxy variables on services and sets `pull_policy: never`.
  - Keeps the registry off candidate-facing networks; only the facilitator,
    jumphost, and cluster host attach to it.
- **Per-session stacks (`facilitator/docker-compose.session.offline.yaml`)**
  - Applied by `dockerComposeProvider.js` when `CKX_OFFLINE=true`.
  - Mounts the same host bundle path read-only into the session's
    `k8s-api-server` and `jumphost` and attaches both to the external
    `ckx-offline-registry` network.
  - Sets `pull_policy: never`, clears proxies, and makes the facilitator start
    session stacks with `--no-build --pull never`.
- **Documentation**
  - `nginx` serves the static snapshot at `/docs-site/` from the mounted
    `docs-site/` directory (`/docs-site` redirects to `/docs-site/docs/home/`).
  - The webapp exposes `/api/ui-config`; on the exam page the **Kubernetes
    Documentation** link switches to `/docs-site/docs/home/` and is labelled
    `Kubernetes Documentation (Offline)` when `CKX_OFFLINE=true`, while an
    additional **Kubernetes Documentation (Online)** menu entry keeps the
    upstream `https://kubernetes.io/docs/home/` available. Override the online
    URL with `CKX_ONLINE_DOCS_URL` on `webapp` if needed. Online deployments
    keep only the upstream link.
  - The in-page search box is rewritten to the local `/docs-site/search/`
    page and runs against the bundled English Pagefind index; search results
    are restricted to documentation pages.
  - In the browser desktop container, Firefox starts on
    `http://nginx/docs-site/docs/home/` and shows both
    **Kubernetes Documentation (Offline)** and
    **Kubernetes Documentation (Online)** bookmarks in its toolbar when
    `CKX_OFFLINE=true`. `CKX_ONLINE_DOCS_URL` overrides the online bookmark.
  - External links inside the snapshot (for example GitHub "edit this page"
    links) and the separate Linux Foundation **Exam Instructions** link remain
    external; all Kubernetes documentation navigation and assets are local.
- **Jumphost**
  - Configures its Docker daemon mirror to
    `http://<offline-registry-ip>:5000` (and adds it to
    `insecure-registries`) before starting `dockerd`, so candidate
    `docker pull`, `docker build` `FROM`, and `docker run` resolve images from
    the bundle registry.
  - Loads `jumphost-images.tar` and `workloads-images.tar` into the session
    Docker daemon.
  - Installs the offline Helm wrapper at `/usr/local/bin/helm` (keeping the
    real binary as `/usr/local/bin/helm.real`) and the legacy
    `docker-compose` binary at `/usr/local/bin/docker-compose`.
  - Installs the offline Docker CLI wrapper at `/usr/local/bin/docker` so
    `docker manifest inspect nginx:1.21.0` answers from the cached manifest
    instead of contacting Docker Hub directly.
  - Persists offline variables in `/etc/ckx-offline-env` for SSH login shells
    and lab scripts.
- **k8s-api-server**
  - Loads `cluster-images.tar` and `workloads-images.tar` on startup.
  - Passes k3d a `registries.config` containing containerd mirror entries for
    `docker.io`, `quay.io`, `ghcr.io`, `gcr.io`, `k8s.gcr.io`, and
    `registry.k8s.io`, all pointing at the resolved local registry IP.
  - Non-Docker-Hub mirrors rewrite `^(.+)$` to `<registry>/$1` so requests hit
    the same repository paths stored in `registry/`. Docker Hub official
    images use `library/<name>` paths without a rewrite.

## Offline Helm wrapper

`scripts/offline/helm` replaces Helm on offline jumphosts. It:

- implements `helm repo add`, `helm repo update`, `helm repo remove`, and
  `helm repo list` from the bundled indexes, writing normal Helm repository
  config/cache files so validation scripts see the expected repository URLs;
- supports local-path and `file://` chart repositories as well as the bundled
  Bitnami/JetStack indexes;
- maps `bitnami/*`, `jetstack/*`, and
  `oci://ghcr.io/nginx/charts/nginx-gateway-fabric` references (including
  `--version`) to bundled chart `.tgz` files for `install`, `upgrade`,
  `template`, `show`, and `pull`;
- delegates all other commands to the real Helm binary.

Bundled chart mappings:

| Reference | Bundled version |
| --- | --- |
| `bitnami/nginx` | `25.2.22` |
| `bitnami/redis` | `28.3.20` |
| `jetstack/cert-manager` | `v1.22.0` |
| `oci://ghcr.io/nginx/charts/nginx-gateway-fabric` | `1.6.0` |

## Lab compatibility in offline mode

Setup scripts that normally download manifests, charts, binaries, or images
were adapted to read the bundle first while preserving online behavior:

- CKA metrics-server and Gateway API labs apply cached manifests from
  `manifests/`.
- CKA/other Helm labs resolve charts through the offline Helm wrapper.
- `other/001` Q9 uses the cached nginx manifest; Q10 tags the bundled stress
  image as `stress:latest`; Q11 installs the bundled legacy `docker-compose`;
  Q12 and Q15 omit network `npm install` steps when building sample images.

Some candidate actions still require resources that cannot be bundled
arbitrarily (package installs from the internet, external URLs, or creating
new images not present in the bundle). In an air-gapped lab, grading and
answers focus on the bundled components, and scripts fail with an explicit
message if a required bundled image or tool is missing.

## Updating an offline deployment

An offline host cannot pull new images. To update:

1. On the connected export host, check out the new CK-X revision and export a
   new bundle with the new tag:
   ```bash
   bash scripts/offline-bundle.sh export \
     --output /srv/ckx-offline-1.1.11 --version 1.1.11
   ```
2. Copy the new bundle to the offline host and verify it.
3. Stop the old stack from its project directory:
   ```bash
   docker compose down --remove-orphans
   ```
4. Install the new bundle into a fresh project directory, or rerun
   `install.sh --offline --bundle <new-bundle>` from the new checkout. Active
   sessions are not migrated; terminate them before switching bundles.

Redis persistence and session state remain in Docker volumes unless removed
with `docker compose down -v --remove-orphans`. The old bundle directory must
remain available while the old stack runs because its registry storage is
bind-mounted read-only.

## Security notes

- The offline registry is internal-only; do not publish port 5000 on the host.
  The lab that starts its own `registry:2` inside a session uses a container
  network port and does not conflict with CK-X's internal registry.
- The bundle is mounted read-only into the services that need it. The host
  Docker socket boundary described in [Security model](../reference/security.md) is unchanged;
  the facilitator still reaches Docker only through `docker-socket-proxy`.
- Proxy variables are cleared in offline Compose services so stale corporate
  proxy settings cannot break local registry or cluster traffic.
- `.env` contains deployment secrets and is written mode `600` by the
  installer; never commit it.

## Troubleshooting

| Symptom | Check |
| --- | --- |
| `preflight` reports bundle verification failed | Re-run `verify --bundle <dir>`; recopy the bundle or fix `SHA256SUMS`. Do not edit `manifest.json` after export. |
| `install.sh --offline --bundle ...` says missing `CKX_OFFLINE_HOST_DIR` | Pass the absolute path; the installer stores its resolved absolute path in `.env`. |
| Services fail with `pull access denied` / `not found` | Load `images/host-images.tar` on the host (`offline-bundle.sh import --set host`) and confirm `.env` has `CKX_OFFLINE=true` and the correct `COMPOSE_FILE`. |
| Candidate `docker pull` or `FROM` fails | Check `docker logs ckx-offline-registry ckx-offline-registry` is healthy and the jumphost logged `Offline Docker registry mirror`. Ensure `ckx-offline-registry` network is attached to the session jumphost/k8s-api-server. |
| k3s pods stuck `ImagePullBackOff` | Check the generated `/tmp/k3d-config.yaml` on k8s-api-server has `registries.config`; confirm the offline registry IP resolves from the k8s-api-server container and contains the repository (`<bundle>/registry/docker/registry/v2/repositories/...`). |
| Helm reports repository not found | Run `helm repo list` and re-add the bundled repo (`helm repo add bitnami https://charts.bitnami.com/bitnami`); the wrapper synthesizes it offline. |
| Desktop page references external CDN | Verify the browser is served by the built webapp image containing `app/public/vendor/`; all `cdn.*` references in the HTML are local `/vendor/...` paths. |
| **Kubernetes Documentation** opens an unreachable site | Confirm the bundle contains `docs-site/docs/home/index.html`, the offline `nginx` container mounts `docs-site/`, and `GET /docs-site/docs/home/` returns `200`. `--docs-dir` can reuse a local mirror when re-exporting. |
| Export fails with `toomanyrequests` | Missing images could not be pulled. Authenticate with `docker login` or use `--skip-pull` after pre-pulling/mirroring, then re-export. |
| Export fails on chart download | Pass `--charts-dir <dir>` with the four `.tgz` files, or retry when the chart repositories are reachable. |

See [Multisession](multisession.md) for concurrent-session capacity and
operations, [HTTP proxy](proxy.md) for online proxy deployments, and
[Security model](../reference/security.md) for the Docker socket threat model.
