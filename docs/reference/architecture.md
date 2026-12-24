# Architecture

CK-X Simulator runs a web UI, a facilitator API, and Kubernetes practice
environments as Docker Compose services. Only `nginx` is published to the host,
at `http://localhost:30080`.

## Service map

| Service | Role | Networks |
| --- | --- | --- |
| `nginx` | Reverse proxy and static entry point; the only published host port (`30080:80`). Proxies `/facilitator/api/*` to `facilitator:3000`. | `ckx-network`, `ckx-sessions` |
| `webapp` | Express + Socket.IO app (`app/`) serving the browser UI, SSH terminal proxy, and VNC proxy. Runs on port `3000` internally. | `ckx-network`, `ckx-sessions` |
| `facilitator` | REST API, lab registry, grading, Redis-backed exam/session state, and Docker Compose session orchestration. Runs on port `3000` internally. | `ckx-network`, `ckx-docker-proxy` |
| `redis` | Exam and multisession state. Uses AOF persistence on the `redis-data` volume. | `ckx-network` |
| `docker-socket-proxy` | Restricted Docker API gateway. Mounts `/var/run/docker.sock` read-only and exposes only the endpoint groups the facilitator needs (`containers`, `images`, `networks`, `volumes`, `info`, `version`, `ping`). | `ckx-docker-proxy` (internal only) |
| `jumphost` | SSH target (`candidate`) used by the facilitator to provision the cluster and run lab setup/validation scripts. | `ckx-network` |
| `k8s-api-server` | Privileged cluster host (container name `kind-cluster` for compatibility) running nested k3d/k3s. | `ckx-network` |
| `remote-desktop` | XFCE desktop with VNC/noVNC and Firefox; served to the browser through the webapp. | `ckx-network` |
| `remote-terminal` | SSH target for the browser terminal. | `ckx-network` |

The cluster implementation is **k3d/k3s**, despite `kind-cluster` in the
container name and some legacy docs. Workers are named
`k3d-<cluster>-agent-N`. The cluster image bakes the k3d CLI and the k3s/k3d
images under `/opt/ckx-images/`, and `kind-cluster/entrypoint.sh` loads them at
startup.

## Request flow

```
browser -> nginx:30080
  |-- /facilitator/api/* -> facilitator:3000
  |-- /api/* ------------> webapp:3000
  |-- /vnc-proxy, /websockify -> webapp -> session remote-desktop:6901
  |-- /ssh (Socket.IO) ----> webapp -> session remote-terminal:22
  `-- everything else ----> webapp (static UI)
```

- Browser API calls go through nginx at `/facilitator/api/`.
- The webapp asks the facilitator for the caller's session targets and proxies
  VNC and terminal traffic; candidates never connect directly to desktops or
  terminals.
- In single-environment mode, targets are static service names from the root
  Compose stack. With multisession enabled, each browser has a signed
  `ckx_session` cookie and targets come from its session record.

## Networks

- `ckx-network`: shared control-plane bridge network for `nginx`, `webapp`,
  `facilitator`, `redis`, `jumphost`, `k8s-api-server`, `remote-desktop`, and
  `remote-terminal` in single-environment mode.
- `ckx-sessions`: shared bridge network joined by `nginx`, `webapp`, and every
  session's `remote-desktop` and `remote-terminal`, so the shared webapp can
  route each browser to the right session containers.
- `ckx-docker-proxy`: internal-only control-plane network joining only
  `docker-socket-proxy` and `facilitator`. Candidate containers must never join
  it.
- `ckx-<session-id>-net` (multisession): per-session network for that session's
  `k8s-api-server`, `jumphost`, `remote-desktop`, `remote-terminal`, and the
  facilitator during provisioning/grading.
- `ckx-offline-registry` (offline bundle): internal network shared by the
  bundled read-only registry and the services that pull from it.

## Volumes

- `redis-data`: Redis AOF data for exam and session state; removed by
  `docker compose down -v`.
- `kube-config`: kubeconfig shared by `k8s-api-server`, `jumphost`, and the
  single-environment stack.
- `static-manifests`: static pod manifests mounted into the cluster host and
  jumphost.
- `ckx-<session-id>-kube` (multisession): per-session kubeconfig volume,
  removed with the session stack.

## Provisioning lifecycle

1. `POST /api/v1/exams` creates an exam. With multisession enabled it also
   creates a session, enforces `MAX_SESSIONS`, and sets the signed
   `ckx_session` cookie.
2. The status starts at `PROVISIONING` while per-session containers start.
   Single-environment mode skips this container phase.
3. The facilitator runs cluster/jumphost preparation and lab setup scripts in
   sequential `q*_setup.sh` order, with status `PREPARING`.
4. When setup succeeds the status becomes `READY`. Failures are reported via
   status/logs and cleaned up.
5. `POST /api/v1/exams/:examId/terminate` answers immediately, then tears down
   the session stack and exam state in the background. The multisession reaper
   and startup reconciliation remove expired sessions and orphaned resources
   labeled `ckx.managed=true`.

## Related documentation

- [Multisession guide](../guides/multisession.md)
- [Offline mode](../guides/offline.md)
- [Security model](security.md)
- [Local development](../getting-started/local-development.md)
