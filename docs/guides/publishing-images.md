# Publishing images

The canonical image release path is the GitHub Actions workflow
[`.github/workflows/publish-images.yml`](../../.github/workflows/publish-images.yml).
It builds all seven CK-X images and publishes them to GitHub Container Registry
(GHCR). A legacy local script is also available for Docker Hub builds.

## GitHub Actions workflow (canonical)

Images built by the workflow:

- `ck-x-remote-desktop`
- `ck-x-webapp`
- `ck-x-nginx`
- `ck-x-jumphost`
- `ck-x-remote-terminal`
- `ck-x-k8s-api-server`
- `ck-x-facilitator`

Triggers:

- Push to `master`: publishes `dev` and `sha-<short>` tags.
- Push a `vX.Y.Z` tag: publishes `X.Y.Z`, `X.Y`, `sha-<short>`, and `latest`.
- Manual `workflow_dispatch` run on `master`: publishes as a `master` run.

Authentication uses the built-in `GITHUB_TOKEN`; no extra repository secrets
are required. Images publish to `ghcr.io/<owner>/ck-x-<service>`.

The default platform is `linux/amd64`. Each image is built locally, scanned
with Trivy for fixable `CRITICAL` CVEs, and pushed only if the scan passes.
Unfixed findings are reported without blocking the build. To publish arm64 as
well, add `docker/setup-qemu-action` and set `platforms: linux/amd64,linux/arm64`
in the workflow.

Installing a published image version:

```dotenv
# .env
CKX_REGISTRY=ghcr.io/hershellayton95
SESSION_IMAGE_TAG=latest   # or a release tag such as 1.1.11
```

```bash
docker compose pull
docker compose up -d
```

The installer prompts for `latest`, `dev`, or a specific tag; for unattended
installs pass `--version <tag>` to `install.sh` or set `CKX_VERSION` before
running `install.ps1`.

## Legacy local build-and-push script

[`scripts/house-keeping/build-and-push.sh`](../../scripts/house-keeping/build-and-push.sh)
builds multi-architecture (`linux/amd64,linux/arm64`) images with Docker Buildx
and pushes them to Docker Hub under
`${DOCKER_HUB_USERNAME}/ck-x-simulator-<component>:<tag>`.

Prerequisites:

- Docker with Buildx support.
- A Docker Hub account and `docker login` (or set `SKIP_LOGIN_CHECK=true` after
  logging in if the script's credential check is inaccurate).
- `DOCKER_HUB_USERNAME` set to your Docker Hub username (the script uses an
  empty registry prefix if it is unset):

```bash
export DOCKER_HUB_USERNAME=yourusername
./scripts/house-keeping/build-and-push.sh
```

The script creates or reuses the `ck-x-multiarch-builder` Buildx builder,
prompts for a tag (default `latest`), lists the images it will build, and asks
for confirmation before pushing. It is kept for legacy Docker Hub publishing;
prefer the GHCR workflow for releases.

## Troubleshooting

- **Login check fails** — run `docker login` and verify Docker Hub credentials,
  or retry with `SKIP_LOGIN_CHECK=true`.
- **Buildx unavailable** — install a Docker version with Buildx enabled.
- **Workflow scan fails** — fix or rebuild the image so fixable `CRITICAL` CVEs
  are removed, then rerun the workflow.
- **Registry pull denied** — for private GHCR packages run `docker login ghcr.io`;
  public packages need no authentication.

## Related documentation

- [Deployment](../getting-started/deployment.md)
- [Full offline mode](offline.md) — bundle export reuses local images and pulls
  only missing ones.
