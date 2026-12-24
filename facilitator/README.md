# Facilitator service

Express API for CK-X Simulator. It owns the lab registry, exam creation and
grading, Redis-backed exam state, SSH jumphost orchestration, and the
multisession session registry. The service listens on port `3000` internally;
browsers reach it through nginx at `/facilitator/api/...`, which maps to the
service's `/api/...` routes.

For the system view, see [Architecture](../docs/reference/architecture.md) and
[Security model](../docs/reference/security.md).

## Responsibilities

- Serve the lab list from `assets/exams/labs.json`.
- Create exams, prepare the cluster through the jumphost, serve sanitized
  questions, grade script labs and MCQ labs, and store results in Redis.
- Run lab setup and validation scripts downloaded from the per-exam
  `assets.tar.gz` archive. `entrypoint.sh` builds that archive at container
  start and removes each lab's `scripts/` tree; rebuild the image after editing
  lab scripts.
- In multisession mode, manage per-session Docker Compose stacks from
  `docker-compose.session.yaml`, enforce `MAX_SESSIONS`, issue signed
  `ckx_session` cookies, reap idle/expired sessions, and reconcile orphaned
  `ckx.managed=true` resources. Docker is reached through
  `tcp://docker-socket-proxy:2375`, never a host socket mount.
- Report readiness through Redis and Docker checks.

## Local development

Requires Node.js 22+, Redis, a reachable jumphost, and (for multisession) a
Docker CLI with Compose access. Run commands from this directory: lab asset
paths are resolved with `process.cwd()`, so starting the service from the
repository root breaks `config.json` and `answers.md` lookups.

```bash
cd facilitator
npm ci
npm run dev
```

Create `facilitator/.env` (or export variables) for local non-Compose use:

```dotenv
PORT=3000
NODE_ENV=development
LOG_LEVEL=info

SSH_HOST=localhost
SSH_PORT=22
SSH_USERNAME=candidate
# Optional password/key; jumphost normally allows passwordless auth
# SSH_PASSWORD=
# SSH_PRIVATE_KEY_PATH=

REMOTE_DESKTOP_HOST=localhost
REMOTE_DESKTOP_PORT=6901

REDIS_HOST=localhost
REDIS_PORT=6379

# Used only when MULTISESSION_ENABLED=true
MULTISESSION_ENABLED=false
MAX_SESSIONS=3
SESSION_SECRET=
INTERNAL_TOKEN=
FACILITATOR_URL=http://localhost:3000
```

A local facilitator has no `assets.tar.gz`; either run it in the container or
create the archives following the note in
[Adding labs](../docs/guides/adding-labs.md). Docker access in multisession
mode needs `DOCKER_HOST` pointed at a reachable Docker API (or the socket proxy)
and the session Compose files available.

Running the full stack from the repository root is the normal development
path; see [Local development](../docs/getting-started/local-development.md).

## Configuration

| Variable | Default | Purpose |
| --- | --- | --- |
| `PORT` | `3000` | Internal HTTP port. |
| `NODE_ENV` | `development` | `prod`/`production` enables multisession secret fail-fast. |
| `LOG_LEVEL` | `info` | Winston log level. |
| `SSH_HOST`, `SSH_PORT`, `SSH_USERNAME` | `jumphost`, `22`, `candidate` | Jumphost used for setup, grading, and cleanup. |
| `SSH_PASSWORD`, `SSH_PRIVATE_KEY_PATH` | — | Optional SSH credentials; passwordless auth is typical in Compose. |
| `REMOTE_DESKTOP_HOST`, `REMOTE_DESKTOP_PORT` | `remote-desktop`, `5000` | Remote desktop service used for clipboard operations. |
| `REDIS_HOST`, `REDIS_PORT` | `localhost`, `6379` | Redis connection. |
| `EXAM_DATA_TTL_SECONDS` | `28800` | Redis TTL for exam info, status, result, and stored MCQ answers. |
| `DOCKER_HOST` | Docker default | `tcp://docker-socket-proxy:2375` in Compose. |
| `MULTISESSION_ENABLED` | `false` | Enables session ownership and per-session stacks. |
| `MAX_SESSIONS` | `3` | Concurrent session cap; excess creates return `429`. |
| `SESSION_SECRET` | — | HMAC key for session cookies; required in production when multisession is enabled (minimum 32 characters). |
| `INTERNAL_TOKEN` | — | Service-to-service token for asset downloads; required in production when multisession is enabled (minimum 16 characters). |
| `ADMIN_TOKEN` | `INTERNAL_TOKEN` | Token for `GET /api/v1/sessions` (`X-Admin-Token` or `X-Internal-Token`). |
| `FACILITATOR_URL` | `http://facilitator:3000` | URL used by per-session jumphosts and the webapp session lookup. |
| `SESSION_IMAGE_TAG` | `latest` | Image tag passed to per-session Compose stacks. |
| `CKX_REGISTRY` | compose default `ghcr.io/hershellayton95` | Registry prefix forwarded to session stacks. |
| `SESSION_TTL_SECONDS` | `28800` | Hard session lifetime and cookie max age. |
| `SESSION_IDLE_SECONDS` | `1800` | Idle expiry; `0` disables idle reaping (hard TTL remains). |
| `SESSION_SWEEP_INTERVAL_SECONDS` | `60` | Reaper/reconciliation interval. |
| `SESSION_CONTROL_NETWORK` | `ckx-sessions` | Shared network for the webapp and session desktops/terminals. |
| `ENV_PROVIDER` | `docker-compose` | Environment provider implementation. |
| `SESSION_COMPOSE_FILE` | repo `docker-compose.session.yaml` | Override the per-session Compose file path. |
| `SESSION_COMPOSE_OFFLINE_FILE` | repo `docker-compose.session.offline.yaml` | Override the offline per-session Compose file. |
| `CKX_OFFLINE` | `false` | Enables offline bundle handling. |
| `CKX_OFFLINE_DIR` | `/opt/ckx-offline` | Bundle mount point inside containers. |
| `CKX_OFFLINE_HOST_DIR` | — | Host-visible bundle path; required when `CKX_OFFLINE=true` in multisession. |
| `CKX_OFFLINE_REGISTRY` | `offline-registry:5000` | Internal read-only registry address. |
| `SELF_CONTAINER_NAME` | `ckx-facilitator` in Compose | Facilitator container attached to per-session networks. |

See [.env.example](../.env.example), [Multisession](../docs/guides/multisession.md),
and [Full offline mode](../docs/guides/offline.md) for related deployment
settings.

## API routes

Base path is `/api` inside the service. Browser calls through nginx use
`/facilitator/api/...`.

Unless noted, exam routes in multisession mode require the signed
`ckx_session` cookie and ownership of the referenced exam. Health and
assessment listing are public. The SSH execute route is an internal API and is
not scoped to a session.

### Health and sessions

| Method | Path | Description |
| --- | --- | --- |
| `GET` | `/api/v1/health` | Readiness: `200` when Redis and Docker both answer, otherwise `503`. |
| `GET` | `/api/v1/sessions/me` | Caller's session and desktop/terminal connection data from the cookie; `404` when multisession is disabled. |
| `GET` | `/api/v1/sessions` | Admin listing with sanitized sessions and in-process metrics; requires admin token. |

### Labs and exams

| Method | Path | Description |
| --- | --- | --- |
| `GET` | `/api/v1/assessments` | Return labs from `assets/exams/labs.json`. `/api/v1/assements` is a permanent legacy alias. |
| `POST` | `/api/v1/exams` | Create an exam from a lab registry entry. Returns `{ id, status, message }`; multisession adds `sessionId` and sets the cookie. Returns `409` when the caller/global pointer already owns an exam, `429` when full. |
| `GET` | `/api/v1/exams/current` | Caller's current exam (`id`, `status`, `info`); `404` if none. |
| `GET` | `/api/v1/exams/:examId/status` | Status payload with `status`, `phase`, `warmUpTimeInSeconds`, and `message`. |
| `GET` | `/api/v1/exams/:examId/events` | Server-Sent Events stream of the same payload (changes only, 15 s heartbeat). |
| `POST` | `/api/v1/exams/:examId/events` | Merge event timestamps such as `examStartTime` and `examEndTime` into exam info. |
| `GET` | `/api/v1/exams/:examId/questions` | Sanitized question list; MCQ `answer` and `explanation` fields are stripped. |
| `GET` | `/api/v1/exams/:examId/assets` | Download the lab's `assets.tar.gz`. |
| `GET` | `/api/v1/exams/:examId/answers` | Download `answers.md` as Markdown. |
| `POST` | `/api/v1/exams/:examId/evaluate` | Start grading. Body may be `{ "answers": { "<id>": "<letter>" } }`; missing answers reuse persisted MCQ answers. Returns status `EVALUATING`. |
| `GET` | `/api/v1/exams/:examId/result` | Stored evaluation result. |
| `POST` | `/api/v1/exams/:examId/terminate` | Destroy the lab environment and exam state. In multisession mode the cookie is cleared and teardown continues in the background. |

Provisioning statuses are `CREATED`, `PROVISIONING`, `PREPARING`, `READY`,
`EVALUATING`, `EVALUATED`, plus failure states such as `PREPARATION_FAILED` and
`EVALUATION_FAILED`. MCQ labs with `skipClusterSetup` become `READY` directly.

### Internal service routes

| Method | Path | Description |
| --- | --- | --- |
| `POST` | `/api/v1/execute` | Run a command on the configured SSH jumphost; body `{ "command": "..." }`. |
| `POST` | `/api/v1/remote-desktop/clipboard` | Copy text to the remote desktop clipboard; body `{ "content": "..." }`; returns `204`. |

### Root

`GET /` returns service name and version. Unknown routes return JSON `404`.

## Tests

```bash
npm test
```

Runs `node --test tests/*.test.js` with Node's built-in runner. No network,
Redis, or Docker is required for the unit suite. End-to-end coverage for the
multisession flow is documented in [tests/e2e/README.md](../tests/e2e/README.md).
