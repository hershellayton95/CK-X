# Security model

CK-X is a training simulator. It runs candidate workloads and a Docker control
plane on the same host. Treat that host as trusted and dedicated: the model
below is designed to stop accidental cross-session access and unsafe defaults,
not to host untrusted tenants or mutually hostile users.

## What is trusted

- **The host and its operator.** Whoever can run `docker` on the host can read
  or change every container, volume, and secret. Nothing in CK-X changes that.
- **The candidate.** A candidate is expected to follow the exercises. A
  determined candidate with shell access can probe the network and the
  cluster; this is acceptable for certification practice, not for production
  multitenancy.
- **Images built from this repository.** Lab images and setup scripts are part
  of the trusted computing base.

## What is isolated

- **Network exposure.** Only nginx publishes a host port (`:30080`). Redis,
  the facilitator, the webapp, the jumphosts, the desktops, the terminals, and
  the API servers are reachable only on Docker networks.
- **Sessions.** Each session gets its own Compose project, network, cluster,
  jumphost, desktop, and terminal. The facilitator scopes every
  `/exams/:examId/*` call to the signed `ckx_session` cookie and rejects a
  session that does not own the exam (`403`).
- **Control plane vs. data plane.** Candidate desktops and terminals join
  `ckx-sessions` and their own session network. They must not join
  `ckx-docker-proxy`, and the socket proxy must not publish a port.
- **Docker API surface.** The facilitator talks to the Docker API through a
  dedicated socket proxy on an internal-only network. The proxy mounts the
  host socket read-only and exposes only the endpoint groups the facilitator
  needs (containers, images, networks, volumes, exec, info, version, ping).
  The proxy is the only service on that network besides the facilitator.

## What the socket proxy is not

The proxy endpoint allowlist is not a sandbox. Access to `CONTAINERS`,
`EXEC`, or `IMAGES` is effectively root-equivalent on a Docker host: a caller
that can create containers or exec into them can mount host paths. The proxy
reduces accidental and opportunistic access; it does not make the Docker
socket safe for untrusted code. Never attach candidate containers to the proxy
network.

## Secrets

When `MULTISESSION_ENABLED=true` and `NODE_ENV=prod`, the facilitator refuses to
start unless:

- `SESSION_SECRET` is at least 32 characters (HMAC key for session cookies)
- `INTERNAL_TOKEN` is at least 16 characters (service-to-service asset
  downloads)

Generate each value independently, for example `openssl rand -hex 32`. Do not
reuse the admin token. `.env` is git-ignored; do not commit it or paste its
values into issues. Rotating `SESSION_SECRET` invalidates active cookies;
rotating `INTERNAL_TOKEN` requires reaping or restarting live sessions (see
[multisession.md](multisession.md)).

## Operator checks

Run the preflight before deploying:

```bash
bash scripts/preflight.sh
```

Fatal checks cover Docker CLI/Compose/daemon access, the Docker socket, the
production secrets above, and the kernel modules nested k3s needs. Warnings
cover a busy port and CPU/RAM below the `MAX_SESSIONS` budget.

Preflight is a guardrail, not a security boundary. It cannot detect a
compromised host, a permissive Docker API proxy configuration, or a candidate
who already has host access. Review `docker-compose.yaml` and the proxy
allowlist before exposing an instance beyond a trusted network.
