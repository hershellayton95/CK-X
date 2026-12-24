# Multisession E2E smoke test

`multisession-smoke.sh` exercises the full multisession path against a running
CK-X stack:

- `/health` readiness and the admin session list
- two concurrent labs (`cka-001`, `ckad-003`) and their
  `PROVISIONING -> PREPARING -> READY` phases
- per-session credentials from `/api/v1/sessions/me`
- cross-session ownership rejection
- assets tarball and question sanitization
- four containers per session and admin-gated session data
- session survival across a facilitator restart
- script-lab grading and MCQ grading (`kcna-001`)
- termination and cleanup of every session the run created

It takes roughly 3-6 minutes on a host with warm images. A cold run that builds
images takes longer.

## Prerequisites

- Docker Engine with the Compose v2 plugin and access to the Docker socket
- the kernel modules required by nested k3s (`vxlan`, `br_netfilter`,
  `xt_comment`, `xt_multiport`, `xt_addrtype`); see `docs/guides/multisession.md`
- at least 12 GB of free RAM for two concurrent labs plus the control plane
- `python3`, `curl`, `tar`, and `openssl` on the host

## Default mode (existing stack)

```bash
bash tests/e2e/multisession-smoke.sh
```

The script requires `http://localhost:30080/health` to return 200 before it
starts. It reads `.env` for `ADMIN_TOKEN` (falling back to `INTERNAL_TOKEN`) and
`INTERNAL_TOKEN`; values are never printed.

Cleanup only touches sessions created by this run: it terminates them through
the API, then removes any remaining containers, networks, and volumes carrying
that session's `ckx.session` label. It never runs `docker compose down`.

The facilitator restart check restarts the `facilitator` service of the Compose
project in the repository root. That is the only mutation applied to the
existing stack.

## Managed mode (dedicated runner)

```bash
E2E_MANAGE_STACK=1 E2E_BUILD=1 bash tests/e2e/multisession-smoke.sh
```

Managed mode:

- writes a temporary env file with freshly generated `SESSION_SECRET`,
  `INTERNAL_TOKEN`, and `ADMIN_TOKEN` (mode `0600`, removed on exit)
- builds the stack when `E2E_BUILD=1`
- runs `docker compose up -d --wait --remove-orphans`
- runs `docker compose down -v --remove-orphans` on exit, including on failure

Because the root compose file fixes network (`ckx-network`, `ckx-sessions`) and
container names, managed mode assumes an exclusive host. Do not run it next to
another CK-X stack.

`CKX_REGISTRY` (default `ckx`) and `SESSION_IMAGE_TAG` (default `e2e`) select
the images used when building.

## Fault-cleanup test

```bash
E2E_FAULT_AFTER_CREATE=1 bash tests/e2e/multisession-smoke.sh
```

This creates both labs and exits 1 immediately without waiting for them. The
EXIT trap must still leave the admin session count at 0 and no
`ckx.managed=true` containers. It exits non-zero by design; that is a pass.
Cleanup waits for in-flight provisioning to settle before terminating, so this
takes about as long as a normal lab start.

## Environment variables

| Variable | Default | Meaning |
| --- | --- | --- |
| `BASE_URL` | `http://localhost:30080` | Stack entry point |
| `E2E_MANAGE_STACK` | `0` | Start and tear down an exclusive stack |
| `E2E_BUILD` | `0` | Build images in managed mode |
| `E2E_FAULT_AFTER_CREATE` | `0` | Exit after creating labs; verify cleanup |
| `E2E_PROJECT` | `ckx-e2e` | Compose project name in managed mode |
| `CKX_REGISTRY` | `ckx` | Image registry prefix in managed mode |
| `SESSION_IMAGE_TAG` | `e2e` | Image tag in managed mode |

## CI

`.github/workflows/test.yml` runs the unit tests on every push and pull request.
The multisession E2E job is manual (`workflow_dispatch`) and targets a runner
labeled `self-hosted, ckx-e2e`; that runner needs Docker, the kernel modules,
and enough RAM for two labs.
