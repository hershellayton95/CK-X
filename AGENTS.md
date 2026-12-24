# AGENTS.md

CK-X Simulator: Docker Compose stack for Kubernetes certification practice labs (CKA/CKAD/CKS/KCNA/KCSA/playground). Only `nginx` is published, at `http://localhost:30080`.

## Service map

- `app/` — Express + Socket.IO web UI, browser SSH terminal, and VNC proxy. Runs on internal port 3000.
- `facilitator/` — REST API, lab registry, grading, Redis-backed exam state, and the multisession session registry. Runs on internal port 3000. Reaches Docker through the restricted dockerd socket proxy on the internal `ckx-docker-proxy` network; with `MULTISESSION_ENABLED=true` it spawns per-session stacks from `facilitator/docker-compose.session.yaml` (containers/networks/volumes labeled `ckx.managed=true`).
- `jumphost/` — SSH target used by `facilitator`; provisions the cluster and runs lab setup/validation scripts.
- `k8s-api-server/` — cluster host. Despite the `kind-cluster` container name and KIND references in docs, the implementation uses **k3d/k3s**; workers are `k3d-<cluster>-agent-N`. The image bakes k3d and the k3s/k3d images under `/opt/ckx-images/`, loaded by `kind-cluster/entrypoint.sh` on startup.
- `remote-terminal/` — SSH target for the browser terminal. Separate from the exam `jumphost`, but joins both the shared control network and its session network so `ssh candidate@<category>9999` reaches that session's jumphost (`cka9999` for CKA, `ckad9999` for CKAD, ...).
- Browser calls go through nginx: `/facilitator/api/` → `facilitator:3000/api/`.

## Commands

```bash
docker compose up -d --build                 # full stack
docker compose up -d --build facilitator     # rebuild after facilitator/lab changes
docker compose logs -f facilitator
docker compose down --volumes --remove-orphans
```

- Prefer `docker compose` directly. `./compose-deploy.sh` at the repo root runs preflight (standalone: `bash scripts/preflight.sh` — Docker access, nested-k3s kernel modules, production secrets), builds, waits for health, and only opens a browser when a desktop session is available.
- Root compose sets `NODE_ENV=prod`; with `MULTISESSION_ENABLED=true` the facilitator exits at startup unless `SESSION_SECRET` (>=32 chars) and `INTERNAL_TOKEN` (>=16 chars) are set (see `.env.example`).
- Local app: `cd app && npm install && npm start`.
- Local facilitator: `cd facilitator && npm install && npm run dev`. Requires Redis (`REDIS_HOST`/`REDIS_PORT`, default `localhost:6379`), a reachable jumphost, and (in multisession) Docker socket access.
- Run the facilitator from `facilitator/`: asset paths are resolved with `process.cwd()`, so starting it from the repo root breaks `config.json`/`assessment.json` loading.
- `app/package-lock.json` and `facilitator/package-lock.json` are committed and Dockerfiles use `npm ci --omit=dev`; regenerate with `npm install --package-lock-only` after dependency changes.

## Verification

- Unit tests: `cd facilitator && npm test` (`node --test tests/*.test.js`, no extra deps). `.github/workflows/test.yml` runs them on every push/PR on Node 22. No lint, typecheck, or formatter is configured (`facilitator` declares `eslint` as a devDependency but has no config or script).
- End-to-end: `bash tests/e2e/multisession-smoke.sh` exercises two concurrent labs, session isolation, the socket-proxy boundary, SSE progress, grading, restart persistence, and cleanup against a running stack. For a dedicated stack use `E2E_MANAGE_STACK=1 E2E_BUILD=1 bash tests/e2e/multisession-smoke.sh` — the fixed compose network names make it exclusive to the host (needs ~12 GB free RAM and the nested-k3s kernel modules). `E2E_FAULT_AFTER_CREATE=1` exits non-zero by design. CI runs this only on `workflow_dispatch` (self-hosted `ckx-e2e` runner); prerequisites and fault cleanup: `tests/e2e/README.md`.
- `.github/workflows/publish-images.yml` builds all seven images and publishes to GHCR on `v*` tags or manual dispatch, gating on fixable `CRITICAL` Trivy CVEs.
- `http://localhost:30080/health` is full readiness: it proxies facilitator `/api/v1/health`, which requires both Redis and Docker to answer. `/nginx-health` is static nginx-only liveness.

## Lab assets

Labs live in `facilitator/assets/exams/<category>/<id>/` and must be registered in `facilitator/assets/exams/labs.json`.

- Standard lab: `config.json`, `assessment.json`, `answers.md`, `scripts/setup/q*_setup.sh`, `scripts/validation/*.sh`.
- At container start, `facilitator/entrypoint.sh` packages each lab's `scripts/` into `assets.tar.gz` (creating an empty `scripts/` dir when absent) and deletes `scripts/` inside the container. The tarball is not committed. Rebuild `facilitator` after editing lab scripts; restarts keep the existing tarball because `scripts/` is gone.
- A local non-Docker facilitator has no `assets.tar.gz`, so the assets endpoint/lab preparation will fail unless you replicate the entrypoint's tar creation.
- Setup scripts run sequentially from `/tmp/exam-assets/scripts/setup/q*_setup.sh`, after the cluster is ready and with `KUBECONFIG` set; a non-zero exit fails preparation. Scripts reached over SSH do not inherit container env — jumphost scripts (`start-jumphost` writes `CLUSTER_NAME`/`FACILITATOR_URL`/`INTERNAL_TOKEN` to `/etc/ckx-env`, which `prepare-exam-env` and `cleanup-exam-env` source) and the `kind-cluster` scripts (`env-setup`/`env-cleanup`, run by the jumphost as `ssh candidate@k8s-api-server`) alike must not rely on Dockerfile `ENV` values.
- Validation scripts run from `/tmp/exam-assets/scripts/validation/<verificationScriptFile>`; exit `0` = pass, non-zero = fail.
- Use `/tmp/exam` for scratch state; cleanup removes `/tmp/exam` and `/tmp/exam-assets`.
- Labs must work under multisession: do not hardcode `localhost:30080` or host ports in setup/validation scripts; use cluster DNS and one namespace per question. Resolve cluster-created node names dynamically from `kubectl get nodes` (`-server-0`/`-agent-N` suffixes; see `docs/guides/adding-labs.md`); fixed names are only acceptable for auxiliary nodes the lab itself creates. `machineHostname` is display-only and follows the category (`cka9999`, `ckad9999`, `cks9999`, `kcna9999`, `kcsa9999`, `playground9999`, `other9999`); the jumphost hostname is set from it, with `ckad9999` kept as a legacy alias.
- Verification `weightage` values determine the score. Actual rank thresholds are hard-coded as 80/60 in `facilitator/src/services/jumphostService.js`; `lowScore`/`mediumScore`/`highScore` in `config.json` are not read.
- MCQ labs: `"skipClusterSetup": true`, questions with `"type": "mcq"`, and `answer` as an option letter. `answer`/`explanation` are stripped server-side before questions reach the browser.
- Playground labs: `"labType": "playground"`, real `workerNodes`, empty `questions` list, and do **not** set `skipClusterSetup`.
- When adapting an external lab, existing labs credit the upstream source in the `labs.json` description; follow that pattern.

## API quirks

- The labs-list route is canonical at `/api/v1/assessments`; the historical misspelling `/api/v1/assements` (sic) remains a permanent alias because older browser builds and bookmarked clients call it.
- Single-environment mode uses the global `current-exam-id` and allows one active exam. With `MULTISESSION_ENABLED=true`, exams are scoped to a signed `ckx_session` cookie, each session owns one exam, `GET /api/v1/sessions/me` (cookie-auth) returns the caller's desktop/terminal credentials (`404` when disabled), and `GET /api/v1/sessions` (header `X-Admin-Token`, falling back to `INTERNAL_TOKEN`) lists live sessions with sanitized env data.
- Provisioning status sequence: `PROVISIONING` (per-session containers) → `PREPARING` (cluster + setup scripts) → `READY`. `GET /api/v1/exams/:id/status` also returns `phase` (`containers`, `cluster`, `ready`); single-environment mode skips the containers phase.
- `GET /api/v1/exams/:id/assets` serves the prebuilt tar; `GET /api/v1/exams/:id/questions` strips MCQ answers and explanations.
- The SSE endpoint `GET /api/v1/exams/:id/events` has its own nginx location in `nginx/default.conf` (buffering off, 1 h read timeout); changing the route path requires editing nginx too.
- In multisession, exam/session state persists in Redis AOF on the `redis-data` volume, so facilitator restarts resume live sessions; single-environment Redis is deliberately ephemeral. `docker compose down --volumes` is the clean reset.

## References

- `docs/README.md` — documentation index.
- `docs/guides/adding-labs.md` — lab format and MCQ/playground variants.
- `docs/guides/multisession.md` — multisession architecture, capacity, operations, troubleshooting, rollback.
- `docs/reference/security.md` — threat model and the restricted Docker socket-proxy boundary.
- `docs/reference/architecture.md` — services, networks, volumes, request flow, and provisioning lifecycle.
- `facilitator/README.md` — facilitator API routes, environment, and tests.
- `.github/PULL_REQUEST_TEMPLATE.md` — PR expectations, including lab test evidence.
