# CK-X Reliability, Security, and UX Hardening Implementation Plan
> **Historical record.** This document is kept for history and rationale.
> Paths and status statements reflect the time it was written; see
> [the documentation index](../README.md) for current documentation.

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [x]`) syntax for tracking.

**Goal:** Ship CI coverage, durable Redis state, real health checks, an in-repo multisession E2E harness, a Docker socket proxy with preflight checks, an assessment route alias, SSE provisioning progress with polling fallback, and headless-safe installer/docs.

**Architecture:** Three phased PRs. Phase 1 adds regression and durability. Phase 2 isolates the Docker control plane behind a dedicated proxy network and adds host preflight. Phase 3 adds the API alias, streaming status, and installer/docs fixes. Every phase is independently shippable.

**Tech Stack:** Node 22, Express 4, Redis 7, Docker Compose v2, Nginx, `node:test`, Bash, GitHub Actions.

**Spec:** [`ckx-hardening-design.md`](ckx-hardening-design.md)

**Status (2026-12-17):** Complete. All three phases merged to `master` (PRs #1–#5); final verification passed.

## Global Constraints

- Node 22, Express 4, Redis 7, Docker Compose v2.
- Only nginx publishes a host port.
- Single-environment mode must keep working.
- Tests use the built-in `node:test` runner; no new test framework.
- Keep `/api/v1/assements` as an alias after adding `/api/v1/assessments`.
- Docker socket proxy attaches only to `ckx-docker-proxy`; never to `ckx-network` or `ckx-sessions`.
- `/health` returns 200 only when Redis and Docker both respond; `/nginx-health` is static.
- E2E default mode must not tear down a developer stack; managed mode may run `docker compose down -v`.
- Never print secrets from `.env` or generated test env files.
- No success claims without command output.

## Review Focus

1. `/health` with Redis down or Docker daemon unreachable: returns 503 promptly, does not hang or return 200. Covered in Task 2.
2. SSE client disconnect or terminal status: stream closes and timers are cleared, no leaked interval. Covered in Task 10.
3. Socket proxy missing an API permission: session creation fails; full E2E must catch it before merge. Covered in Task 8.
4. E2E failure mid-run: cleanup removes only that run's sessions; default mode never tears down the developer stack. Covered in Task 5 fault test.
5. Redis container recreation: exam/session keys survive; `down -v` still resets. Covered in Task 4.

---

## Phase 1: Reliability and Regression Coverage

### Task 1: CI unit tests

**Files:**
- Create: `.github/workflows/test.yml`

**Interfaces:**
- Consumes: existing `facilitator/package.json` `test` script.
- Produces: required PR/push status check `facilitator-tests`.

- [x] **Step 1: Write the workflow**

```yaml
name: Tests
on:
  push:
  pull_request:

permissions:
  contents: read

jobs:
  facilitator-tests:
    runs-on: ubuntu-latest
    timeout-minutes: 10
    defaults:
      run:
        working-directory: facilitator
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-node@v4
        with:
          node-version: '22'
          cache: npm
          cache-dependency-path: facilitator/package-lock.json
      - run: npm ci
      - run: npm test
```

- [x] **Step 2: Run the same commands locally**

Run: `cd facilitator && npm ci && npm test`
Expected: 15 tests pass, 0 fail.

- [x] **Step 3: Validate YAML syntax**

Run: `python3 -c 'import yaml; yaml.safe_load(open(".github/workflows/test.yml"))'`
Expected: no output, exit 0.

- [x] **Step 4: Commit**

```bash
git add .github/workflows/test.yml
git commit -m "ci: run facilitator unit tests"
```

### Task 2: Real health endpoint

**Files:**
- Create: `facilitator/src/services/healthService.js`
- Create: `facilitator/src/controllers/healthController.js`
- Create: `facilitator/src/routes/healthRoutes.js`
- Create: `facilitator/tests/healthService.test.js`
- Modify: `facilitator/src/utils/redisClient.js`
- Modify: `facilitator/src/app.js`

**Interfaces:**
- Produces:
  - `redisClient.ping(): Promise<string>`
  - `healthService.getHealth(): Promise<{healthy: boolean, checks: {redis: 'ok'|'down', docker: 'ok'|'down'}}>`
  - `GET /api/v1/health` → 200 healthy, 503 degraded.
- Consumes: `redisClient.getClient()`.

- [x] **Step 1: Write failing tests**

Create `facilitator/tests/healthService.test.js`:

```js
const { test, beforeEach, afterEach, mock } = require('node:test');
const assert = require('node:assert/strict');
const childProcess = require('node:child_process');
const redisClient = require('../src/utils/redisClient');
const logger = require('../src/utils/logger');
const healthService = require('../src/services/healthService');

beforeEach(() => {
  for (const method of ['info', 'warn', 'error', 'debug']) {
    mock.method(logger, method, () => {});
  }
});

afterEach(() => mock.restoreAll());

function dockerOk() {
  mock.method(childProcess, 'execFile', (cmd, args, opts, cb) => cb(null, '29.0.0\n', ''));
}
function dockerDown() {
  mock.method(childProcess, 'execFile', (cmd, args, opts, cb) => cb(new Error('daemon down')));
}

test('getHealth is healthy when Redis and Docker respond', async () => {
  mock.method(redisClient, 'ping', async () => 'PONG');
  dockerOk();
  const result = await healthService.getHealth();
  assert.equal(result.healthy, true);
  assert.deepEqual(result.checks, { redis: 'ok', docker: 'ok' });
});

test('getHealth is degraded when Redis is down', async () => {
  mock.method(redisClient, 'ping', async () => { throw new Error('redis down'); });
  dockerOk();
  const result = await healthService.getHealth();
  assert.equal(result.healthy, false);
  assert.deepEqual(result.checks, { redis: 'down', docker: 'ok' });
});

test('getHealth is degraded when Docker is down', async () => {
  mock.method(redisClient, 'ping', async () => 'PONG');
  dockerDown();
  const result = await healthService.getHealth();
  assert.equal(result.healthy, false);
  assert.deepEqual(result.checks, { redis: 'ok', docker: 'down' });
});
```

- [x] **Step 2: Run tests to verify failure**

Run: `cd facilitator && node --test tests/healthService.test.js`
Expected: FAIL, module `../src/services/healthService` not found.

- [x] **Step 3: Implement the health pieces**

Add to `redisClient.js`:

```js
async function ping() {
  const client = await getClient();
  return client.ping();
}
```

Export `ping` from `redisClient.js`.

Implement `healthService.js`:

```js
const childProcess = require('node:child_process');
const redisClient = require('../utils/redisClient');
const logger = require('../utils/logger');

const DOCKER_TIMEOUT_MS = 3000;

function checkRedis() {
  return redisClient.ping().then(() => 'ok').catch(() => 'down');
}

function checkDocker() {
  return new Promise((resolve) => {
    childProcess.execFile(
      'docker',
      ['version', '--format', '{{.Server.Version}}'],
      { timeout: DOCKER_TIMEOUT_MS },
      (error) => resolve(error ? 'down' : 'ok')
    );
  });
}

async function getHealth() {
  const [redis, docker] = await Promise.all([checkRedis(), checkDocker()]);
  return { healthy: redis === 'ok' && docker === 'ok', checks: { redis, docker } };
}

module.exports = { getHealth };
```

Implement `healthController.js`:

```js
const healthService = require('../services/healthService');

async function getHealth(req, res) {
  const result = await healthService.getHealth();
  return res.status(result.healthy ? 200 : 503).json({
    status: result.healthy ? 'healthy' : 'degraded',
    checks: result.checks
  });
}

module.exports = { getHealth };
```

Create `healthRoutes.js` with `router.get('/', healthController.getHealth)` and register in `app.js`:

```js
app.use('/api/v1/health', healthRoutes);
```

- [x] **Step 4: Run tests**

Run: `cd facilitator && npm test`
Expected: all tests pass, including 3 new health tests.

- [x] **Step 5: Commit**

```bash
git add facilitator/src/utils/redisClient.js facilitator/src/services/healthService.js \
  facilitator/src/controllers/healthController.js facilitator/src/routes/healthRoutes.js \
  facilitator/src/app.js facilitator/tests/healthService.test.js
git commit -m "feat(facilitator): add real readiness endpoint"
```

### Task 3: Wire health through nginx and Compose

**Files:**
- Modify: `nginx/default.conf`
- Modify: `docker-compose.yaml`

**Interfaces:**
- Consumes: `GET /api/v1/health` from Task 2.
- Produces: `GET /health` (full readiness), `GET /nginx-health` (static).

- [x] **Step 1: Replace the static health location**

In `nginx/default.conf`, replace `location /health` with:

```nginx
  location = /health {
    access_log off;
    set $facilitator_upstream http://facilitator:3000;
    proxy_pass $facilitator_upstream/api/v1/health;
    proxy_http_version 1.1;
    proxy_set_header Host $host;
    proxy_read_timeout 10s;
  }

  location = /nginx-health {
    access_log off;
    return 200 "healthy\n";
  }
```

- [x] **Step 2: Point the facilitator healthcheck at the new endpoint**

In `docker-compose.yaml`, change the facilitator healthcheck test to:

```yaml
      test: ["CMD", "wget", "-q", "-O", "-", "http://localhost:3000/api/v1/health"]
```

- [x] **Step 3: Verify configuration and behavior**

Run: `docker compose config -q`
Expected: exit 0.

Run the stack, then:

```bash
curl -fsS http://localhost:30080/health
curl -fsS http://localhost:30080/nginx-health
docker compose stop facilitator
curl -sS -o /dev/null -w '%{http_code}\n' http://localhost:30080/health
curl -fsS http://localhost:30080/nginx-health
docker compose start facilitator
```

Expected: first two return healthy; `/health` returns 503 or 502 while facilitator is stopped; `/nginx-health` stays 200.

- [x] **Step 4: Commit**

```bash
git add nginx/default.conf docker-compose.yaml
git commit -m "feat(health): proxy readiness through nginx"
```

### Task 4: Persist Redis data

**Files:**
- Modify: `docker-compose.yaml`
- Modify: `docs/multisession.md`

**Interfaces:**
- Produces: named volume mounted at `/data` for Redis.

- [x] **Step 1: Add the volume**

Under the Redis service:

```yaml
    volumes:
      - redis-data:/data
```

Under top-level `volumes:`:

```yaml
  redis-data:
```

- [x] **Step 2: Verify state survives container recreation**

Run:

```bash
docker compose up -d redis
docker compose exec -T redis redis-cli set ckx:persist-check ok
docker compose rm -sf redis
docker compose up -d redis
docker compose exec -T redis redis-cli get ckx:persist-check
docker compose exec -T redis redis-cli del ckx:persist-check
```

Expected: final `get` prints `ok`; `del` prints `1`.

- [x] **Step 3: Document reset behavior**

Add to `docs/multisession.md`: `docker compose down` keeps Redis state; `docker compose down -v` deletes it and is the clean-reset command.

- [x] **Step 4: Commit**

```bash
git add docker-compose.yaml docs/multisession.md
git commit -m "fix(redis): persist state across container recreation"
```

### Task 5: In-repo E2E harness

**Files:**
- Create: `tests/e2e/multisession-smoke.sh`
- Create: `tests/e2e/README.md`
- Modify: `.github/workflows/test.yml`

**Interfaces:**
- Consumes: `/health`, session/exam APIs, Docker Compose.
- Produces: `tests/e2e/multisession-smoke.sh` exit 0 on pass, non-zero on failure.
- Env: `BASE_URL` (default `http://localhost:30080`), `E2E_MANAGE_STACK` (default `0`), `E2E_BUILD` (default `0`), `E2E_FAULT_AFTER_CREATE` (default `0`).

- [x] **Step 1: Move and parameterize the existing harness**

Use `/tmp/opencode/ckx-multisession-smoke-v3.sh` as the baseline. Keep these assertions:

- `/health` healthy.
- Admin session list empty.
- Two labs: `cka-001`, `ckad-003`.
- Phase sequence `PROVISIONING (containers)` → `PREPARING (cluster)` → `READY`.
- `/sessions/me` env has desktop/terminal hosts and passwords.
- Cross-session status returns 403.
- Assets tar valid; questions strip `answer` and `explanation`.
- Exactly 4 containers per session.
- Admin list shows 2 READY sessions.
- Facilitator restart preserves both sessions.
- Grading returns a result with `percentageScore` and `evaluationResults`.
- Terminate removes sessions and managed containers.
- `kcna-001` returns `READY`, session has no env, 60 questions, 100% score, cleanup to zero.

Add lifecycle behavior:

```bash
E2E_MANAGE_STACK="${E2E_MANAGE_STACK:-0}"
E2E_BUILD="${E2E_BUILD:-0}"
E2E_FAULT_AFTER_CREATE="${E2E_FAULT_AFTER_CREATE:-0}"
```

- Default: require a healthy stack; refuse to start if `/health` is not 200.
- Default cleanup: terminate only exams/sessions created by this run; remove only `ckx.managed=true` leftovers for those sessions.
- Managed: create a temp env file with test-only secrets, optionally build, `docker compose --env-file "$ENV_FILE" up -d --wait`, and on exit `docker compose --env-file "$ENV_FILE" down -v --remove-orphans`.
- Fault mode: after creating the two exams, exit 1 deliberately; the trap must still clean those sessions.

- [x] **Step 2: Add the optional self-hosted CI job**

Append to `.github/workflows/test.yml`:

```yaml
  multisession-e2e:
    if: github.event_name == 'workflow_dispatch'
    runs-on: [self-hosted, ckx-e2e]
    timeout-minutes: 45
    steps:
      - uses: actions/checkout@v4
      - run: E2E_MANAGE_STACK=1 E2E_BUILD=1 bash tests/e2e/multisession-smoke.sh
```

- [x] **Step 3: Document usage**

Create `tests/e2e/README.md` with prerequisites (Docker socket, k3s modules, 12 GB free RAM), default command, managed command, fault test, duration (~5-10 minutes), and cleanup semantics.

- [x] **Step 4: Verify**

Run: `bash -n tests/e2e/multisession-smoke.sh`
Expected: exit 0.

Run default against a healthy stack:
`bash tests/e2e/multisession-smoke.sh`
Expected: `SMOKE TEST PASSED`.

Run fault cleanup:
`E2E_FAULT_AFTER_CREATE=1 bash tests/e2e/multisession-smoke.sh`
Expected: non-zero exit; afterward admin session count is 0 and no `ckx.managed=true` containers remain.

- [x] **Step 5: Commit**

```bash
git add tests/e2e .github/workflows/test.yml
git commit -m "test(e2e): add in-repo multisession smoke harness"
```

---

## Phase 2: Security and Host Preflight

### Task 6: Preflight script

**Files:**
- Create: `scripts/preflight.sh`

**Interfaces:**
- Produces: exit 0 when fatal checks pass, non-zero on fatal failure; warnings do not fail.

- [x] **Step 1: Implement checks**

Fatal:
- `docker` and `docker compose` available.
- `docker info` succeeds.
- Docker socket path writable (`/var/run/docker.sock` by default).
- When `MULTISESSION_ENABLED=true`: `SESSION_SECRET` length >= 32, `INTERNAL_TOKEN` length >= 16.
- When `MULTISESSION_ENABLED=true`: modules `vxlan`, `br_netfilter`, `xt_comment`, `xt_multiport`, `xt_addrtype` available.

Warnings:
- Port 30080 occupied.
- CPU/RAM below `MAX_SESSIONS * (2.5 CPU, 5 GB)`.
- Modules missing when multisession is disabled.

Use a `module_available()` helper that checks `/sys/module/<name>` and `/lib/modules/$(uname -r)/modules.builtin`.

- [x] **Step 2: Verify**

Run: `bash -n scripts/preflight.sh`
Expected: exit 0.

Run: `MULTISESSION_ENABLED=false bash scripts/preflight.sh; echo $?`
Expected: exit 0 on this host.

Run with a broken PATH and absolute bash:
`env PATH=/tmp/empty /bin/bash scripts/preflight.sh; echo $?`
Expected: non-zero and a clear missing-Docker message.

- [x] **Step 3: Commit**

```bash
git add scripts/preflight.sh
git commit -m "feat(scripts): add host preflight checks"
```

### Task 7: Security documentation

**Files:**
- Modify: `docs/multisession.md`
- Create: `docs/security.md`

**Interfaces:**
- Consumes: preflight behavior from Task 6.
- Produces: threat model and trusted-host requirement.

- [x] **Step 1: Write `docs/security.md`**

Cover: Docker control plane is root-equivalent; CK-X runs on a trusted host; only nginx is published; `SESSION_SECRET`/`INTERNAL_TOKEN` are required in production; proxy endpoint allowlist is not a sandbox; candidate containers must not reach the proxy network; preflight is a check, not a hardening boundary.

- [x] **Step 2: Link it**

Add a short section to `docs/multisession.md` linking `security.md` and listing the preflight command.

- [x] **Step 3: Verify links and commands**

Run: `grep -R "security.md\|preflight.sh" docs README.md`
Expected: both referenced.

- [x] **Step 4: Commit**

```bash
git add docs/security.md docs/multisession.md
git commit -m "docs(security): document docker control plane threat model"
```

### Task 8: Docker socket proxy

**Files:**
- Modify: `docker-compose.yaml`
- Modify: `tests/e2e/multisession-smoke.sh`

**Interfaces:**
- Consumes: `tecnativa/docker-socket-proxy:0.3.0`.
- Produces: facilitator `DOCKER_HOST=tcp://docker-socket-proxy:2375`; no facilitator socket mount.

- [x] **Step 1: Add the proxy service and network**

```yaml
  docker-socket-proxy:
    image: tecnativa/docker-socket-proxy:0.3.0
    environment:
      CONTAINERS: "1"
      IMAGES: "1"
      NETWORKS: "1"
      VOLUMES: "1"
      EXEC: "1"
      INFO: "1"
      VERSION: "1"
      PING: "1"
    volumes:
      - /var/run/docker.sock:/var/run/docker.sock:ro
    networks:
      - ckx-docker-proxy
    restart: unless-stopped
    healthcheck:
      test: ["CMD", "wget", "-q", "-O", "-", "http://localhost:2375/version"]
      interval: 10s
      timeout: 5s
      retries: 5
```

Top-level network:

```yaml
  ckx-docker-proxy:
    name: ckx-docker-proxy
    driver: bridge
    internal: true
```

- [x] **Step 2: Rewire the facilitator**

- Remove `/var/run/docker.sock:/var/run/docker.sock`.
- Add `DOCKER_HOST=tcp://docker-socket-proxy:2375`.
- Add `ckx-docker-proxy` to facilitator networks.
- Add `depends_on` entry `docker-socket-proxy: {condition: service_healthy}`.

- [x] **Step 3: Add isolation assertion to E2E**

After sessions are READY, assert:

```bash
docker network inspect ckx-docker-proxy --format '{{range .Containers}}{{.Name}} {{end}}' \
  | grep -q "docker-socket-proxy"
docker network inspect ckx-docker-proxy --format '{{range .Containers}}{{.Name}} {{end}}' \
  | grep -q "ckx-facilitator"
```

Also assert no session container name appears in `ckx-docker-proxy`.

- [x] **Step 4: Verify through the proxy**

Run: `docker compose up -d --wait`
Run: `bash tests/e2e/multisession-smoke.sh`
Expected: full pass. If Compose fails on a missing proxy endpoint, add only the required allowlist entry and rerun. If it still fails, stop: do not merge a partial proxy.

- [x] **Step 5: Commit**

```bash
git add docker-compose.yaml tests/e2e/multisession-smoke.sh
git commit -m "feat(security): isolate docker socket behind proxy"
```

---

## Phase 3: API, Streaming UX, Installer, and Docs

### Task 9: Assessment route alias

**Files:**
- Modify: `facilitator/src/app.js`
- Modify: `app/public/js/index.js`
- Modify: `tests/e2e/multisession-smoke.sh`

**Interfaces:**
- Produces: `/api/v1/assessments` and `/api/v1/assements` both serve the labs list.

- [x] **Step 1: Register both paths**

```js
app.use('/api/v1/assessments', assessmentRoutes);
app.use('/api/v1/assements', assessmentRoutes);
```

- [x] **Step 2: Update the browser caller**

Change `app/public/js/index.js` from `/facilitator/api/v1/assements/` to `/facilitator/api/v1/assessments/`.

- [x] **Step 3: Assert both routes in E2E**

Add curl checks for both paths, expecting HTTP 200 and a JSON `labs` array.

- [x] **Step 4: Verify**

Run: `cd facilitator && npm test`
Run: `bash tests/e2e/multisession-smoke.sh`
Expected: pass; both assessment paths return 200.

- [x] **Step 5: Commit**

```bash
git add facilitator/src/app.js app/public/js/index.js tests/e2e/multisession-smoke.sh
git commit -m "feat(api): add canonical assessments route alias"
```

### Task 10: SSE provisioning progress

**Files:**
- Create: `facilitator/src/services/examStatusService.js`
- Create: `facilitator/src/services/examEventsService.js`
- Create: `facilitator/tests/examStatusService.test.js`
- Create: `facilitator/tests/examEventsService.test.js`
- Modify: `facilitator/src/controllers/examController.js`
- Modify: `facilitator/src/routes/examRoutes.js`
- Modify: `app/public/js/index.js`
- Modify: `nginx/default.conf`

**Interfaces:**
- Produces:
  - `buildStatusPayload(examId, examInfo, status, {multisessionEnabled}): {id, status, phase, warmUpTimeInSeconds, message}`
  - `formatSseEvent(payload): string`
  - `isTerminalStatus(status): boolean`
  - `streamExamStatus(req, res, {getExamInfo, getExamStatus, multisessionEnabled, intervalMs = 1000, heartbeatMs = 15000, timers = {setInterval, clearInterval}}): Promise<void>`
  - `GET /api/v1/exams/:examId/events` → `text/event-stream`
- Consumes: `redisClient.getExamInfo`, `redisClient.getExamStatus`, `requireExamOwnership`.

- [x] **Step 1: Write failing payload tests**

`examStatusService.test.js`:

```js
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { buildStatusPayload } = require('../src/services/examStatusService');

test('READY is phase ready', () => {
  const p = buildStatusPayload('e1', { warmUpTimeInSeconds: 180 }, 'READY', { multisessionEnabled: true });
  assert.equal(p.phase, 'ready');
  assert.equal(p.warmUpTimeInSeconds, 180);
});

test('CREATED and PROVISIONING are containers in multisession', () => {
  assert.equal(buildStatusPayload('e1', {}, 'CREATED', { multisessionEnabled: true }).phase, 'containers');
  assert.equal(buildStatusPayload('e1', {}, 'PROVISIONING', { multisessionEnabled: true }).phase, 'containers');
});

test('PREPARING is cluster', () => {
  assert.equal(buildStatusPayload('e1', {}, 'PREPARING', { multisessionEnabled: true }).phase, 'cluster');
});

test('single-environment CREATED is cluster', () => {
  assert.equal(buildStatusPayload('e1', {}, 'CREATED', { multisessionEnabled: false }).phase, 'cluster');
});
```

`examEventsService.test.js`:

```js
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { formatSseEvent, isTerminalStatus } = require('../src/services/examEventsService');

test('formatSseEvent emits one data frame', () => {
  assert.equal(formatSseEvent({ status: 'READY' }), 'data: {"status":"READY"}\n\n');
});

test('terminal statuses close the stream', () => {
  for (const s of ['READY', 'PREPARATION_FAILED', 'CLEANUP_FAILED', 'EVALUATION_FAILED']) {
    assert.equal(isTerminalStatus(s), true);
  }
  assert.equal(isTerminalStatus('PREPARING'), false);
});

test('stream clears timers when the client disconnects', async () => {
  const { EventEmitter } = require('node:events');
  const { streamExamStatus } = require('../src/services/examEventsService');
  const req = new EventEmitter();
  const writes = [];
  const res = {
    setHeader() {},
    flushHeaders() {},
    write(chunk) { writes.push(chunk); },
    end() {}
  };
  const cleared = [];
  let nextId = 1;
  let tick;
  const timers = {
    setInterval(fn) { tick = fn; return nextId++; },
    clearInterval(id) { cleared.push(id); }
  };

  await streamExamStatus(req, res, {
    getExamInfo: async () => ({ warmUpTimeInSeconds: 180 }),
    getExamStatus: async () => 'PREPARING',
    multisessionEnabled: true,
    intervalMs: 10,
    heartbeatMs: 10,
    timers
  });

  assert.ok(writes.some((chunk) => chunk.includes('PREPARING')));
  req.emit('close');
  assert.deepEqual(cleared, [1, 2]);
  assert.equal(typeof tick, 'function');
});
```

- [x] **Step 2: Run tests to verify failure**

Run: `cd facilitator && node --test tests/examStatusService.test.js tests/examEventsService.test.js`
Expected: FAIL, modules not found.

- [x] **Step 3: Implement services and refactor status**

- Move the phase/message logic from `examController.getExamStatus` into `buildStatusPayload`.
- `examController.getExamStatus` calls it.
- `examEventsService` exports `formatSseEvent`, `isTerminalStatus`, and `streamExamStatus(req, res, {getExamInfo, getExamStatus, multisessionEnabled, intervalMs = 1000, heartbeatMs = 15000})`.
- Stream behavior: headers `Content-Type: text/event-stream`, `Cache-Control: no-cache`, `Connection: keep-alive`; send current payload immediately; poll every `intervalMs`; emit only on change; heartbeat comment every `heartbeatMs`; clear both timers on terminal status or `req.on('close')`. Use the injected `timers` object so the disconnect test can observe cleanup.

- [x] **Step 4: Add controller and route**

Controller `streamExamStatus`:
- Load exam info; 404 if missing.
- Delegate to `examEventsService.streamExamStatus`.

Route:

```js
router.get('/:examId/events', attachSession, requireExamOwnership, examController.streamExamStatus);
```

- [x] **Step 5: Add nginx streaming location**

Before the generic `/facilitator/api/` location:

```nginx
  location ~ ^/facilitator/api/v1/exams/[^/]+/events$ {
    set $facilitator_upstream http://facilitator:3000;
    rewrite ^/facilitator/api/(.*)$ /api/$1 break;
    proxy_pass $facilitator_upstream;
    proxy_http_version 1.1;
    proxy_set_header Host $host;
    proxy_set_header Connection '';
    proxy_buffering off;
    proxy_cache off;
    proxy_read_timeout 3600s;
  }
```

- [x] **Step 6: Update the browser with fallback**

In `app/public/js/index.js`:
- Add `watchExamStatus(examId)` that opens `EventSource('/facilitator/api/v1/exams/${examId}/events')`.
- On message: parse payload, update progress/message using the same logic as `pollExamStatus`, resolve on `READY`, reject on failure statuses.
- On `error`: close the EventSource and call `pollExamStatus(examId)` only if the stream has not already settled. A normal close after `READY` must not start polling.
- Replace the two existing `pollExamStatus(data.id)` call sites with `watchExamStatus(data.id)`.

- [x] **Step 7: Verify**

Run: `cd facilitator && npm test`
Expected: all tests pass.

Run the stack; create a lab; confirm the browser shows progress. Then:
- Stop the facilitator after READY and confirm the UI fallback does not crash.
- `curl -N -b <cookie> http://localhost:30080/facilitator/api/v1/exams/<id>/events` emits `data:` frames and closes on READY.

- [x] **Step 8: Commit**

```bash
git add facilitator/src/services/examStatusService.js facilitator/src/services/examEventsService.js \
  facilitator/src/controllers/examController.js facilitator/src/routes/examRoutes.js \
  facilitator/tests/examStatusService.test.js facilitator/tests/examEventsService.test.js \
  app/public/js/index.js nginx/default.conf
git commit -m "feat(ux): stream provisioning progress over sse"
```

### Task 11: Installer and docs

**Files:**
- Modify: `compose-deploy.sh`
- Modify: `scripts/COMPOSE-DEPLOY.md`
- Modify: `README.md`
- Modify: `docs/multisession.md`

**Interfaces:**
- Consumes: `scripts/preflight.sh` from Task 6.
- Produces: headless-safe deploy script, no fixed sleeps, k3d check.

- [x] **Step 1: Update `compose-deploy.sh`**

- Parse `--skip-preflight`.
- Run `bash scripts/preflight.sh` before build unless skipped; abort on fatal.
- Replace `open http://...` with:

```bash
if [ "$(uname -s)" = "Darwin" ]; then
  open "http://${HOST_IP}:30080"
elif [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] && command -v xdg-open >/dev/null 2>&1; then
  xdg-open "http://${HOST_IP}:30080"
else
  print_info "Open http://${HOST_IP}:30080 in a browser"
fi
```

- Replace fixed sleeps with `docker compose up -d --wait --remove-orphans` and bounded readiness checks.
- Replace the KIND check with:

```bash
docker compose exec -T k8s-api-server k3d cluster list | grep -q "${CLUSTER_NAME:-cluster}"
```

- [x] **Step 2: Update docs**

- `scripts/COMPOSE-DEPLOY.md`: remove stale paths/KIND wording, document `--skip-preflight`.
- `README.md`: link preflight, `/health` vs `/nginx-health`, E2E command.
- `docs/multisession.md`: Redis persistence/reset, socket proxy, preflight.

- [x] **Step 3: Verify**

Run: `bash -n compose-deploy.sh`
Expected: exit 0.

Run: `MULTISESSION_ENABLED=false bash scripts/preflight.sh`
Expected: exit 0.

Run the deploy script against the local test stack with test images:
`CKX_REGISTRY=ckx SESSION_IMAGE_TAG=test ./compose-deploy.sh --skip-preflight`
Expected: services healthy, k3d cluster detected, printed URL, no `open` failure on headless host.

- [x] **Step 4: Commit**

```bash
git add compose-deploy.sh scripts/COMPOSE-DEPLOY.md README.md docs/multisession.md
git commit -m "fix(deploy): headless-safe installer and refreshed docs"
```

### Task 12: Final verification

**Files:** none.

- [x] **Step 1: Run unit tests**

Run: `cd facilitator && npm test`
Expected: all pass, 0 fail.

- [x] **Step 2: Run full E2E**

Run: `bash tests/e2e/multisession-smoke.sh`
Expected: `SMOKE TEST PASSED`.

- [x] **Step 3: Run fault cleanup**

Run: `E2E_FAULT_AFTER_CREATE=1 bash tests/e2e/multisession-smoke.sh`
Expected: non-zero exit; afterward session count 0 and no managed containers.

- [x] **Step 4: Verify routes and health**

Run:

```bash
curl -fsS http://localhost:30080/health
curl -fsS http://localhost:30080/nginx-health
curl -fsS http://localhost:30080/facilitator/api/v1/assessments/ >/dev/null
curl -fsS http://localhost:30080/facilitator/api/v1/assements/ >/dev/null
```

Expected: all exit 0.

- [x] **Step 5: Confirm clean tree**

Run: `git status --short`
Expected: empty.

- [x] **Step 6: Report evidence**

Record exact commands and results for the final summary. No success claim without output.


---

## Completion evidence (2026-12-17)

- `cd facilitator && npm test`: 29/29 passed (also verified on Node 22 container).
- `bash tests/e2e/multisession-smoke.sh`: `SMOKE TEST PASSED`, `default_rc=0`; two concurrent labs, proxy isolation, SSE, restart persistence, grading, cleanup.
- `E2E_FAULT_AFTER_CREATE=1 bash tests/e2e/multisession-smoke.sh`: `fault_rc=1` expected; cleanup left `sessions=0` and `managed_containers=0`.
- Routes/health on rebuilt stack: `/health` 200, `/nginx-health` 200, `/facilitator/api/v1/assessments/` 200, `/facilitator/api/v1/assements/` 200.
- `git status --short`: empty after commit.