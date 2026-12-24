# CK-X Reliability, Security, and UX Hardening Design
> **Historical record.** This document is kept for history and rationale.
> Paths and status statements reflect the time it was written; see
> [the documentation index](../README.md) for current documentation.

Date: 2026-12-15
Status: Draft for approval

## Intent

Close the highest-value operational gaps found while verifying multisession
mode: missing regression CI, out-of-repo E2E coverage, loss of Redis state on
container recreation, misleading health checks, root-equivalent Docker socket
access, the frozen API typo, polling-only provisioning progress, and installer
drift.

The work is split into three independently shippable phases so each change can
be verified and rolled back on its own.

## Goals

1. Catch facilitator regressions on every push and pull request.
2. Keep the multisession E2E flow in the repository and runnable by a developer.
3. Preserve session and exam state across Redis container recreation.
4. Make `/health` reflect real facilitator readiness.
5. Remove the facilitator's direct host Docker socket mount.
6. Add a preflight check for host prerequisites.
7. Serve a correct `/api/v1/assessments` route while keeping the old alias.
8. Stream provisioning status with SSE while retaining polling fallback.
9. Make the deployment helper work on headless Linux and stop depending on
   stale fixed sleeps.

## Non-goals

- Multi-host scheduling or Kubernetes-backed control plane.
- Rootless per-session clusters or dropping `privileged: true` from the
  cluster host.
- New labs, grading changes, or exam content.
- User accounts, billing, or internet-facing hardening beyond the Docker
  control plane.
- Replacing Redis with a durable database.

## Anti-goals

- A security change that silently breaks `docker compose` session lifecycle.
- A health endpoint that stays green when Redis or Docker is unavailable.
- Removing the old assessment route before every caller is migrated.
- An SSE implementation that breaks the existing polling flow or the browser
  terminal/VNC paths.
- CI that requires privileged Docker on hosted GitHub runners and becomes
  flaky.

## Constraints

- Node 22, Express 4, Redis 7, Docker Compose v2.
- Facilitator runs in its own container with `docker` and `docker compose` CLI.
- Only nginx publishes a host port.
- Existing single-environment mode must keep working.
- Existing tests use the built-in `node:test` runner; no new test framework.
- Docker socket proxy must support the API calls Compose actually makes.

## Approaches Considered

### A. One branch, one PR

All eight changes in one branch. Fastest to start, but mixes a security change,
streaming, and CI in one review. Rejected: too much surface for one rollback.

### B. Three phased PRs (chosen)

1. Reliability and regression coverage.
2. Security and host preflight.
3. API, streaming UX, and installer/docs.

Each phase is shippable and tested. Chosen because it keeps risk isolated and
allows verification of the socket proxy against the existing E2E flow before
the UX work lands.

### C. Parallel worktrees

One agent per phase. Faster wall-clock, but phases touch the same compose,
nginx, and documentation files. Merge conflicts outweigh the speed. Rejected.

## Phase 1: Reliability and Regression Coverage

### 1.1 CI unit tests

Add `.github/workflows/test.yml`:

- Trigger on `push` and `pull_request`.
- Job on `ubuntu-latest`, Node 22.
- `cd facilitator && npm ci && npm test`.
- Add `bash -n tests/e2e/*.sh` so the E2E entrypoint cannot rot syntactically.

No lint job: the repository has an ESLint dependency but no config. Adding a
config is separate work.

### 1.2 In-repo E2E harness

Move the working multisession smoke flow to `tests/e2e/multisession-smoke.sh`.

- Read settings from `.env` without printing secrets.
- Use `docker compose` from the repository root.
- Verify: two concurrent labs, phase transitions, per-session isolation,
  assets/questions sanitization, facilitator restart survival, grading,
  termination, MCQ `READY` without an environment, and zero leftovers.
- Add `tests/e2e/README.md` with prerequisites, invocation, expected duration,
  and cleanup.
- Trap cleanup so failed runs remove sessions and managed stacks.
- Default lifecycle: run against an already-running stack and clean only the
  sessions this run created. Never run `docker compose down` against a
  developer's stack by default.
- Managed mode (`E2E_MANAGE_STACK=1`): start the root stack with test overrides
  and ephemeral secrets, then `docker compose down -v` on exit. CI uses this
  mode.
- Managed mode creates `.env` from `.env.example` with test-only secrets and
  does not touch an existing `.env`.

Default to local execution. Add an optional `workflow_dispatch` job guarded by
a self-hosted runner label (`ckx-e2e`). The job runs the harness in managed
stack mode with ephemeral test secrets. Hosted runners are not used for the
full flow because privileged k3s is slow and flaky there.

### 1.3 Redis durability

Mount a named volume at `/data` on the root Redis service and keep
`--appendonly yes`.

- Volume name: `ckx-redis-data` (Compose project prefix applies).
- `docker compose down` keeps state.
- `docker compose down -v` wipes it, as expected for a clean reset.
- Document the reset command and stale-state behavior in
  `docs/multisession.md`.

### 1.4 Real readiness

Add `GET /api/v1/health` to the facilitator:

- Redis check: `PING` with a short timeout.
- Docker check: `docker version --format '{{.Server.Version}}'`; this fails if
  the daemon is unreachable.
- Response `200` when both pass, `503` when either fails.
- Body: `status`, `checks.redis`, `checks.docker`, optional `version`.
- No authentication; it exposes health only, not configuration or secrets.

Nginx:

- `location = /health` proxies to the facilitator health endpoint.
- `location = /nginx-health` keeps a static nginx liveness response.
- SSE-relevant buffering settings are added in Phase 3.

Update compose health checks to use the facilitator endpoint. A dead facilitator
or Redis must make `/health` fail. This intentionally changes the old static
behavior; `/nginx-health` covers nginx-only liveness.

Tests:

- Unit-test the health handler with mocked Redis and Docker success/failure.
- E2E asserts `/health` returns `healthy`.

## Phase 2: Security and Host Preflight

### 2.1 Docker socket proxy

Add `docker-socket-proxy` (pinned `tecnativa/docker-socket-proxy:0.3.0`) on a
dedicated internal network, `ckx-docker-proxy`, shared only with the
facilitator.

Do not attach the proxy to `ckx-network` or `ckx-sessions`: candidate-accessible
containers must not be able to reach the Docker API.

Facilitator changes:

- Remove `/var/run/docker.sock` mount.
- Set `DOCKER_HOST=tcp://docker-socket-proxy:2375`.
- Attach the facilitator to `ckx-docker-proxy` in addition to `ckx-network`.
- Keep the process user as-is initially; revisit root only after the proxy
  works.
- `depends_on` the proxy with a health condition.

Proxy changes:

- Mount the host socket into the proxy only, read-only.
- Start with a narrow allowlist: containers, images, networks, volumes, exec,
  info, version, ping.
- Add endpoints only when Compose demonstrably needs them.
- Do not publish the proxy port.

Verification gate: the full multisession E2E flow must pass through the proxy,
including session container creation, inspection, network/volume handling, and
removal. Proxy work ships only after that passes. If Compose requires an API
surface that cannot be safely allowed, do not merge a partially working proxy:
merge preflight + threat documentation as Phase 2a, keep the direct socket
mount, and record the limitation prominently. The proxy remains blocked work,
not a shipped regression.

### 2.2 Host preflight

Add `scripts/preflight.sh`, read-only.

Fatal checks:

- Docker CLI and Compose v2 missing.
- Docker daemon unreachable.
- Docker socket path not writable by the invoking user.
- Multisession production secrets missing or too short
  (`SESSION_SECRET` < 32, `INTERNAL_TOKEN` < 16).
- Required kernel modules missing when `MULTISESSION_ENABLED=true`.

Warnings:

- Published port `30080` already occupied; an existing stack may be running.
- CPU or RAM below the documented budget for `MAX_SESSIONS`.
- Kernel modules missing when multisession is disabled.

The script exits non-zero on fatal checks and prints warnings without failing.
Document it in `docs/multisession.md` and the README installation section.

### 2.3 Security docs

Add a short threat-model section: Docker control plane is root-equivalent even
with a proxy; run CK-X on a trusted host; only nginx is published; secrets are
required in production; proxy endpoints are an allowlist, not a sandbox.

## Phase 3: API, Streaming UX, Installer, and Docs

### 3.1 Assessment route alias

- Register `assessmentRoutes` at both `/api/v1/assessments` and the legacy
  `/api/v1/assements`.
- Update `app/public/js/index.js` to call the correct path.
- Keep the alias indefinitely so old clients and bookmarks keep working.
- Add a route-level test or E2E curl assertion for both paths.

### 3.2 SSE provisioning progress

Add `GET /api/v1/exams/:examId/events`:

- Cookie-authenticated and ownership-checked like the status route.
- `Content-Type: text/event-stream`.
- Emit the current status immediately, then on change.
- Server-side poll every 1 second; emit only when status/phase changes.
- Heartbeat comment every 15 seconds.
- Close on terminal status (`READY`, failure states) or client disconnect.
- Event payload matches the existing status response: `status`, `phase`,
  `warmUpTimeInSeconds`, `message`.

Browser:

- Connect with `EventSource`.
- On `READY`, keep the existing redirect.
- On error, fall back to the existing `pollExamStatus` implementation.
- Keep the elapsed-time progress bar; use server phase for the message.

Nginx:

- Disable proxy buffering and raise read timeout for the events path only.

Tests:

- Unit-test event formatting/selection logic if extracted.
- Manual browser verification of success and fallback.
- E2E `curl --no-buffer` smoke for the event stream is optional; do not make it
  a hard gate.

### 3.3 Installer and docs

`compose-deploy.sh`:

- Run `scripts/preflight.sh` before build; abort on fatal checks.
  `--skip-preflight` overrides.
- Replace unconditional `open` with OS/display detection:
  `xdg-open`, `open` on macOS, otherwise print the URL.
- Replace fixed `sleep 15` / `sleep 30` waits with `docker compose up -d --wait`
  and bounded readiness checks.
- Replace the KIND cluster check with the actual k3d check used by this
  repository.
- Keep the script non-fatal on optional checks.

Docs:

- Fix stale paths and KIND references.
- Document `/health` vs `/nginx-health`.
- Document Redis persistence and reset.
- Document the E2E harness and optional self-hosted job.
- Document preflight and the socket proxy limitation.
- Update README testing and multisession sections to match.

## Testing Strategy

- Every phase: `cd facilitator && npm test`.
- Every phase that changes compose or runtime behavior: full multisession E2E.
- Phase 1: health unit tests, E2E health assertion, Redis restart test (restart
  Redis, confirm session/exam state remains).
- Phase 2: E2E through the socket proxy; `scripts/preflight.sh` on this host.
- Phase 3: both assessment paths, browser SSE success + forced fallback,
  headless installer dry run, docs review.
- No claims of success without command output.

## Rollout

Three pull requests, in order.

- Phase 2a (preflight + threat docs) ships regardless.
- Phase 2b (socket proxy) ships only if the full E2E flow passes through it.
  If blocked, it stays out and the direct socket mount is documented as a
  trusted-host limitation.
- Phase 3 can land independently if proxy work is blocked.

## Decisions Left to the Builder

- Exact proxy environment allowlist, expanded only as Compose requires.
- Whether the health endpoint caches Docker checks; default is no caching.
- SSE extraction boundaries and event payload helper names.
- Exact preflight module list and RAM/CPU thresholds.
- Installer UI text and color handling.