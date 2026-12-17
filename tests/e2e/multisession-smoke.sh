#!/usr/bin/env bash
# End-to-end smoke test for the CK-X multisession stack.
#
# Default mode exercises an already-running stack. It starts exams, grades
# them, terminates them, and removes only the sessions it created. It never
# runs `docker compose down`.
#
# Managed mode (E2E_MANAGE_STACK=1) brings up an exclusive stack from a
# temporary env file and tears it down with `docker compose down -v` on exit.
# It is intended for a dedicated self-hosted runner.
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$SCRIPT_DIR/../.." && pwd)
cd "$ROOT"

BASE_URL=${BASE_URL:-http://localhost:30080}
E2E_MANAGE_STACK=${E2E_MANAGE_STACK:-0}
E2E_BUILD=${E2E_BUILD:-0}
E2E_FAULT_AFTER_CREATE=${E2E_FAULT_AFTER_CREATE:-0}
E2E_PROJECT=${E2E_PROJECT:-ckx-e2e}
CKX_REGISTRY=${CKX_REGISTRY:-ckx}
SESSION_IMAGE_TAG=${SESSION_IMAGE_TAG:-e2e}

tmp=$(mktemp -d)
env_file=''
created_exams=()
created_jars=()
test_sids=()

compose() {
  if [ "$E2E_MANAGE_STACK" = 1 ]; then
    docker compose -p "$E2E_PROJECT" --env-file "$env_file" "$@"
  else
    docker compose "$@"
  fi
}

json_field() {
  python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$1" "$2"
}

lab_payload() {
  python3 - "$1" <<'PY'
import json, sys
labs = json.load(open('facilitator/assets/exams/labs.json'))['labs']
lab = next((x for x in labs if x['id'] == sys.argv[1]), None)
if not lab:
    raise SystemExit(f'lab not found: {sys.argv[1]}')
print(json.dumps(lab))
PY
}

session_ids_for_created_exams() {
  local body="$tmp/cleanup-sessions.json" code
  code=$(curl -sS -o "$body" -w '%{http_code}' \
    -H "X-Admin-Token: $ADMIN_TOKEN" "$BASE_URL/facilitator/api/v1/sessions" || true)
  [ "$code" = 200 ] || { admin_last_count='unknown'; return 0; }
  python3 - "$body" "${created_exams[@]}" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
wanted = set(sys.argv[2:])
print('\n'.join(s['id'] for s in data['sessions'] if s.get('examId') in wanted))
PY
}

admin_count() {
  curl -fsS -H "X-Admin-Token: $ADMIN_TOKEN" \
    "$BASE_URL/facilitator/api/v1/sessions" 2>/dev/null \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["count"])' 2>/dev/null \
    || echo 'unknown'
}

remove_session_resources() {
  local sid=$1
  docker ps -aq --filter "label=ckx.session=$sid" | xargs -r docker rm -f >/dev/null 2>&1 || true
  docker network ls -q --filter "label=ckx.session=$sid" | xargs -r docker network rm >/dev/null 2>&1 || true
  docker volume ls -q --filter "label=ckx.session=$sid" | xargs -r docker volume rm >/dev/null 2>&1 || true
}

wait_settled() {
  # Let in-flight provisioning reach a terminal status before terminating.
  # Otherwise a late status update can resurrect a session after cleanup.
  local i exam jar n code status
  for i in "${!created_exams[@]}"; do
    exam=${created_exams[$i]}
    jar=${created_jars[$i]}
    for n in $(seq 1 60); do
      code=$(curl -sS -o "$tmp/settle-$i.json" -w '%{http_code}' -b "$jar" \
        "$BASE_URL/facilitator/api/v1/exams/$exam/status" || true)
      [ "$code" = 200 ] || break
      status=$(json_field "$tmp/settle-$i.json" status 2>/dev/null || echo '')
      case "$status" in
        READY|*_FAILED) break ;;
      esac
      sleep 3
    done
  done
}

cleanup() {
  local status=$?
  set +e
  trap - EXIT
  local i sid resolved

  if [ "${#created_exams[@]}" -gt 0 ]; then
    wait_settled
  fi

  # Resolve session ids while the facilitator (and its Redis) is still up.
  if [ "${#created_exams[@]}" -gt 0 ]; then
    resolved=$(session_ids_for_created_exams)
    while IFS= read -r sid; do
      [ -n "$sid" ] && test_sids+=("$sid")
    done <<< "$resolved"
  fi

  # Ask the facilitator to terminate every exam this run created.
  for i in "${!created_exams[@]}"; do
    curl -sS -o /dev/null -X POST -b "${created_jars[$i]}" \
      "$BASE_URL/facilitator/api/v1/exams/${created_exams[$i]}/terminate" || true
  done

  # Give background teardown a bounded chance. Re-terminate if a late
  # provisioning update recreated a record, and force-remove our own labels.
  local waited=0 clean=0
  while [ "$waited" -lt 120 ]; do
    resolved=$(session_ids_for_created_exams)
    local pending=0 live
    for sid in "${test_sids[@]}" $resolved; do
      remove_session_resources "$sid"
      live=$(docker ps -q --filter "label=ckx.session=$sid" | wc -l)
      [ "$live" -eq 0 ] || pending=1
    done
    if [ -z "$resolved" ] && [ "$pending" -eq 0 ]; then
      clean=$((clean + 1))
      [ "$clean" -ge 2 ] && break
    else
      clean=0
      for i in "${!created_exams[@]}"; do
        curl -sS -o /dev/null -X POST -b "${created_jars[$i]}" \
          "$BASE_URL/facilitator/api/v1/exams/${created_exams[$i]}/terminate" || true
      done
    fi
    sleep 2
    waited=$((waited + 2))
  done
  for sid in "${test_sids[@]}"; do
    remove_session_resources "$sid"
  done

  local leak=0
  resolved=$(session_ids_for_created_exams)
  [ -z "$resolved" ] || leak=1
  for sid in "${test_sids[@]}" $resolved; do
    [ -z "$(docker ps -aq --filter "label=ckx.session=$sid")" ] || leak=1
    [ -z "$(docker network ls -q --filter "label=ckx.session=$sid")" ] || leak=1
    [ -z "$(docker volume ls -q --filter "label=ckx.session=$sid")" ] || leak=1
  done
  if [ "$leak" = 1 ]; then
    echo 'CLEANUP FAILED: session records or labeled resources remain' >&2
    status=2
  fi

  if [ "$E2E_MANAGE_STACK" = 1 ]; then
    compose down -v --remove-orphans >/dev/null 2>&1 || true
    [ -n "$env_file" ] && rm -f "$env_file"
  fi

  rm -rf "$tmp"
  exit "$status"
}
trap cleanup EXIT

managed_setup() {
  env_file="$tmp/e2e.env"
  local secret internal admin
  secret=$(openssl rand -hex 32)
  internal=$(openssl rand -hex 24)
  admin=$(openssl rand -hex 24)
  umask 077
  cat > "$env_file" <<EOF
NODE_ENV=prod
MULTISESSION_ENABLED=true
MAX_SESSIONS=3
SESSION_SECRET=$secret
INTERNAL_TOKEN=$internal
ADMIN_TOKEN=$admin
CKX_REGISTRY=$CKX_REGISTRY
SESSION_IMAGE_TAG=$SESSION_IMAGE_TAG
EOF
  # shellcheck disable=SC1090
  set -a; . "$env_file"; set +a
  # ADMIN_TOKEN is not part of the facilitator container unless the root
  # compose passes it; it accepts INTERNAL_TOKEN as an alias.
  ADMIN_TOKEN=${ADMIN_TOKEN:-$INTERNAL_TOKEN}

  if [ "$E2E_BUILD" = 1 ]; then
    echo "== build stack ($CKX_REGISTRY/*:$SESSION_IMAGE_TAG) =="
    compose build
  fi
  echo '== start managed stack =='
  # Start from a clean project: a SIGKILLed run can leave Redis session
  # records and managed containers behind.
  compose down -v --remove-orphans >/dev/null 2>&1 || true
  compose up -d --wait --remove-orphans
}

load_existing_env() {
  if [ -f .env ]; then
    set -a
    # shellcheck disable=SC1091
    . ./.env
    set +a
  fi
  ADMIN_TOKEN=${ADMIN_TOKEN:-${INTERNAL_TOKEN:-}}
  if [ -z "$ADMIN_TOKEN" ]; then
    echo 'ADMIN_TOKEN or INTERNAL_TOKEN must be set for the admin API' >&2
    exit 1
  fi
}

wait_health() {
  local code='' i
  for i in $(seq 1 90); do
    code=$(curl -sS -o /dev/null -w '%{http_code}' "$BASE_URL/health" || true)
    [ "$code" = 200 ] && return 0
    sleep 2
  done
  echo "stack is not healthy: GET /health returned $code" >&2
  return 1
}

create_lab() {
  local lab=$1 jar=$2 body="$tmp/create-$1.json"
  local payload
  payload=$(lab_payload "$lab")
  local code
  code=$(curl -sS -o "$body" -w '%{http_code}' \
    -c "$jar" -b "$jar" -H 'Content-Type: application/json' \
    -d "$payload" "$BASE_URL/facilitator/api/v1/exams/")
  echo "create $lab: HTTP $code $(cat "$body")" >&2
  [ "$code" = 201 ] || return 1
  CREATED_EXAM=$(json_field "$body" id)
  created_exams+=("$CREATED_EXAM")
  created_jars+=("$jar")
}

check_assessment_routes() {
  local path code
  for path in assessments assements; do
    code=$(curl -sS -o "$tmp/labs-$path.json" -w '%{http_code}' \
      "$BASE_URL/facilitator/api/v1/$path/")
    echo "  /api/v1/$path/: HTTP $code"
    [ "$code" = 200 ] || return 1
    python3 - "$tmp/labs-$path.json" <<'PY'
import json, sys
labs = json.load(open(sys.argv[1]))
assert isinstance(labs, list) and labs, 'expected a non-empty lab list'
for lab in labs:
    assert lab.get('id') and lab.get('assetPath'), lab
print(f'  {len(labs)} labs listed')
PY
  done
}

wait_ready() {
  local exam=$1 jar=$2 label=$3 body="$tmp/status-$3.json"
  local last='' i status phase
  for i in $(seq 1 180); do
    local code
    code=$(curl -sS -o "$body" -w '%{http_code}' -b "$jar" "$BASE_URL/facilitator/api/v1/exams/$exam/status")
    if [ "$code" != 200 ]; then
      echo "$label status HTTP $code: $(cat "$body")"
      return 1
    fi
    status=$(json_field "$body" status)
    phase=$(json_field "$body" phase)
    if [ "$status/$phase" != "$last" ]; then
      echo "$label: $status ($phase)"
      last="$status/$phase"
    fi
    case "$status" in
      READY) return 0 ;;
      PREPARATION_FAILED|CLEANUP_FAILED|EVALUATION_FAILED) return 1 ;;
    esac
    sleep 5
  done
  echo "$label did not become READY"
  return 1
}

check_session_me() {
  local jar=$1 label=$2 body="$tmp/me-$2.json" code
  code=$(curl -sS -o "$body" -w '%{http_code}' -b "$jar" "$BASE_URL/facilitator/api/v1/sessions/me")
  echo "$label sessions/me: HTTP $code"
  cat "$body"; echo
  [ "$code" = 200 ] || return 1
  python3 - "$body" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
env = d.get('env') or {}
for key in ('remoteDesktopHost', 'remoteTerminalHost', 'vncPassword', 'remoteTerminalPassword'):
    assert env.get(key), f'missing {key}'
PY
  local sid
  sid=$(json_field "$body" sessionId)
  test_sids+=("$sid")
}

check_cross_session() {
  local jar=$1 other_exam=$2 label=$3 code
  code=$(curl -sS -o /dev/null -w '%{http_code}' -b "$jar" "$BASE_URL/facilitator/api/v1/exams/$other_exam/status")
  echo "$label cross-session status: HTTP $code"
  [ "$code" = 403 ]
}

check_containers() {
  local sid=$1 label=$2
  echo "$label containers:"
  docker ps --filter "label=ckx.session=$sid" --format '  {{.Names}}\t{{.Status}}'
  local count
  count=$(docker ps -q --filter "label=ckx.session=$sid" | wc -l)
  [ "$count" -eq 4 ] || { echo "$label expected 4 containers, got $count"; return 1; }
}

check_proxy_isolation() {
  local sid1=$1 sid2=$2 members
  echo '== docker socket proxy isolation =='
  members=$(docker network inspect ckx-docker-proxy \
    --format '{{range .Containers}}{{.Name}} {{end}}')
  echo "  members: $members"
  echo "$members" | grep -q 'docker-socket-proxy' || {
    echo 'docker-socket-proxy is not attached to ckx-docker-proxy'
    return 1
  }
  echo "$members" | grep -q 'ckx-facilitator' || {
    echo 'facilitator is not attached to ckx-docker-proxy'
    return 1
  }
  if echo "$members" | grep -Eq "$sid1|$sid2"; then
    echo 'a session container is attached to ckx-docker-proxy'
    return 1
  fi
  docker inspect ckx-facilitator \
    --format '{{range .Config.Env}}{{println .}}{{end}}' \
    | grep -qx 'DOCKER_HOST=tcp://docker-socket-proxy:2375' || {
    echo 'facilitator is not configured for the socket proxy'
    return 1
  }
  if docker inspect ckx-facilitator \
      --format '{{range .Mounts}}{{println .Source}}{{end}}' \
      | grep -qx '/var/run/docker.sock'; then
    echo 'facilitator still mounts the host Docker socket'
    return 1
  fi
  echo '  proxy network and facilitator configuration are isolated'

  local code
  code=$(curl -sS -o /dev/null -w '%{http_code}' \
    "$BASE_URL/facilitator/api/v1/sessions")
  [ "$code" = 401 ] || { echo "admin session list without token returned $code, expected 401"; return 1; }
  echo '  admin session list rejects requests without a token'
}

check_sse_progress() {
  local exam=$1 jar=$2 label=$3 out="$tmp/sse-$3.txt" ttfb
  ttfb=$(curl -sS -N --max-time 8 -b "$jar" -o "$out" -w '%{time_starttransfer}' \
    "$BASE_URL/facilitator/api/v1/exams/$exam/events" || true)
  grep -q '^data: ' "$out" || { echo "$label SSE produced no data frames"; return 1; }
  # The first frame is sent immediately. A buffered response would only
  # arrive when the connection closes, so bound time-to-first-byte.
  awk -v t="$ttfb" 'BEGIN { exit !(t > 0 && t <= 5) }' || {
    echo "$label SSE first byte after ${ttfb:-unknown}s (buffered or stalled)"
    return 1
  }
  python3 - "$out" <<'PY'
import json, sys
frames = [line[len('data: '):] for line in open(sys.argv[1]) if line.startswith('data: ')]
assert frames, 'no SSE data frames'
for frame in frames:
    payload = json.loads(frame)
    assert payload.get('id'), payload
    assert payload.get('status'), payload
    assert payload.get('phase') in ('containers', 'cluster', 'ready'), payload
print(f'  {len(frames)} SSE frame(s): {", ".join(json.loads(f)["status"] for f in frames)}')
PY
}

check_sse_closes_on_ready() {
  local exam=$1 jar=$2 label=$3 out="$tmp/sse-close-$3.txt" start rc
  start=$(date +%s)
  timeout 10 curl -sS -N -b "$jar" \
    "$BASE_URL/facilitator/api/v1/exams/$exam/events" > "$out" && rc=0 || rc=$?
  [ "$rc" -eq 0 ] || { echo "$label SSE did not close after READY (curl $rc)"; return 1; }
  [ "$(( $(date +%s) - start ))" -le 5 ] || { echo "$label SSE close was too slow"; return 1; }
  grep -q '"status":"READY"' "$out" || { echo "$label SSE did not report READY"; return 1; }
  echo "  $label SSE closed after READY"
}

check_assets_and_questions() {
  local exam=$1 jar=$2 label=$3 assets="$tmp/assets-$3.tar.gz" questions="$tmp/questions-$3.json" code
  code=$(curl -sS -o "$assets" -w '%{http_code}' -H "X-Internal-Token: $INTERNAL_TOKEN" \
    "$BASE_URL/facilitator/api/v1/exams/$exam/assets")
  echo "$label assets: HTTP $code, $(stat -c%s "$assets") bytes"
  [ "$code" = 200 ]
  tar -tzf "$assets" >/dev/null

  code=$(curl -sS -o "$questions" -w '%{http_code}' -b "$jar" \
    "$BASE_URL/facilitator/api/v1/exams/$exam/questions")
  echo "$label questions: HTTP $code"
  [ "$code" = 200 ]
  python3 - "$questions" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
qs = d.get('questions') or []
assert qs, 'no questions returned'
for q in qs:
    assert 'answer' not in q, f"answer leaked for question {q.get('id')}"
    assert 'explanation' not in q, f"explanation leaked for question {q.get('id')}"
print(f'  {len(qs)} questions, answers stripped')
PY
}

wait_results() {
  local exam=$1 jar=$2 label=$3 body="$tmp/result-$3.json" i code=''
  for i in $(seq 1 90); do
    code=$(curl -sS -o "$body" -w '%{http_code}' -b "$jar" \
      "$BASE_URL/facilitator/api/v1/exams/$exam/result")
    [ "$code" = 200 ] && break
    sleep 2
  done
  [ "$code" = 200 ] || { cat "$body"; return 1; }
  echo "$body"
}

terminate() {
  local exam=$1 jar=$2 label=$3 code
  code=$(curl -sS -o "$tmp/terminate-$label.json" -w '%{http_code}' -b "$jar" \
    -X POST "$BASE_URL/facilitator/api/v1/exams/$exam/terminate")
  echo "terminate $label: HTTP $code $(cat "$tmp/terminate-$label.json")"
  [ "$code" = 200 ]
}

if [ "$E2E_MANAGE_STACK" = 1 ]; then
  managed_setup
else
  echo "== using existing stack at $BASE_URL =="
  wait_health
  load_existing_env
fi

echo '== health =='
curl -fsS "$BASE_URL/health"; echo

echo '== assessment routes =='
check_assessment_routes

echo '== admin session list (before) =='
curl -fsS -H "X-Admin-Token: $ADMIN_TOKEN" "$BASE_URL/facilitator/api/v1/sessions" | tee "$tmp/sessions-before.json"; echo
python3 - "$tmp/sessions-before.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d['count'] == 0, f"expected empty session list, got {d['count']}"
PY

jar1="$tmp/jar1"; jar2="$tmp/jar2"
create_lab cka-001 "$jar1"; exam1=$CREATED_EXAM
create_lab ckad-003 "$jar2"; exam2=$CREATED_EXAM
echo "exam1=$exam1 exam2=$exam2"

if [ "$E2E_FAULT_AFTER_CREATE" = 1 ]; then
  echo 'FAULT INJECTION: exiting after create; cleanup must still remove both sessions'
  exit 1
fi

check_sse_progress "$exam1" "$jar1" cka-001

wait_ready "$exam1" "$jar1" cka-001
wait_ready "$exam2" "$jar2" ckad-003

check_session_me "$jar1" cka-001
check_session_me "$jar2" ckad-003
check_cross_session "$jar1" "$exam2" cka-001
check_cross_session "$jar2" "$exam1" ckad-003
check_assets_and_questions "$exam1" "$jar1" cka-001
check_assets_and_questions "$exam2" "$jar2" ckad-003

sid1=$(json_field "$tmp/me-cka-001.json" sessionId)
sid2=$(json_field "$tmp/me-ckad-003.json" sessionId)
check_containers "$sid1" cka-001
check_containers "$sid2" ckad-003
check_proxy_isolation "$sid1" "$sid2"

echo '== admin session list (after) =='
curl -fsS -H "X-Admin-Token: $ADMIN_TOKEN" "$BASE_URL/facilitator/api/v1/sessions" | tee "$tmp/sessions-after.json"; echo
python3 - "$tmp/sessions-after.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d['count'] == 2, f"expected 2 sessions, got {d['count']}"
statuses = sorted(s['status'] for s in d['sessions'])
assert statuses == ['READY', 'READY'], statuses
for s in d['sessions']:
    assert s.get('env'), 'missing env'
PY

echo '== restart facilitator, then verify sessions survive =='
compose restart facilitator
code=''
for i in $(seq 1 60); do
  code=$(curl -sS -o "$tmp/sessions-restart.json" -w '%{http_code}' \
    -H "X-Admin-Token: $ADMIN_TOKEN" "$BASE_URL/facilitator/api/v1/sessions")
  [ "$code" = 200 ] && break
  sleep 2
done
echo "admin after restart: HTTP $code"
[ "$code" = 200 ] || { cat "$tmp/sessions-restart.json"; exit 1; }
cat "$tmp/sessions-restart.json"; echo
python3 - "$tmp/sessions-restart.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d['count'] == 2, f"expected 2 sessions after restart, got {d['count']}"
PY
wait_ready "$exam1" "$jar1" cka-001-after-restart
wait_ready "$exam2" "$jar2" ckad-003-after-restart
check_assets_and_questions "$exam1" "$jar1" cka-001-after-restart

echo '== evaluate a script lab =='
body="$tmp/evaluate.json"
code=$(curl -sS -o "$body" -w '%{http_code}' -b "$jar1" \
  -H 'Content-Type: application/json' -d '{}' \
  "$BASE_URL/facilitator/api/v1/exams/$exam1/evaluate")
echo "evaluate cka-001: HTTP $code $(cat "$body")"
[ "$code" = 200 ] || exit 1

body=$(wait_results "$exam1" "$jar1" cka-001)
echo "result cka-001: HTTP 200"
python3 - "$body" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))['data']
assert isinstance(d['percentageScore'], int), d
print(f"  score={d['percentageScore']}% rank={d['rank']} questions={len(d['evaluationResults'])}")
PY

code=$(curl -sS -o /dev/null -w '%{http_code}' -b "$jar1" \
  "$BASE_URL/facilitator/api/v1/exams/$exam1/answers")
echo "answers cka-001: HTTP $code"
[ "$code" = 200 ]

echo '== terminate both sessions =='
terminate "$exam1" "$jar1" cka-001
terminate "$exam2" "$jar2" ckad-003

for i in $(seq 1 60); do
  count=$(admin_count)
  live=$(docker ps -q --filter label=ckx.managed=true | wc -l)
  if [ "$count" = 0 ] && [ "$live" = 0 ]; then break; fi
  sleep 2
done
echo "sessions=$count managed_containers=$live"
[ "$count" = 0 ]
[ "$live" = 0 ]
created_exams=(); created_jars=(); test_sids=()

echo '== MCQ lab (skipClusterSetup) =='
jar3="$tmp/jar3"
create_lab kcna-001 "$jar3"; exam3=$CREATED_EXAM
wait_ready "$exam3" "$jar3" kcna-001
check_sse_closes_on_ready "$exam3" "$jar3" kcna-001
check_assets_and_questions "$exam3" "$jar3" kcna-001

# The session registry must not be stuck in CREATED when no cluster is needed.
curl -fsS -H "X-Admin-Token: $ADMIN_TOKEN" \
  "$BASE_URL/facilitator/api/v1/sessions" > "$tmp/sessions-mcq.json"
python3 - "$tmp/sessions-mcq.json" "$exam3" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
s = next((x for x in d['sessions'] if x.get('examId') == sys.argv[2]), None)
assert s, 'MCQ session missing from admin listing'
assert s['status'] == 'READY', s['status']
assert s.get('env') is None, 'MCQ session should not have an environment'
print(f"  session {s['id']} is READY without an environment")
PY

python3 - > "$tmp/mcq-answers.json" <<'PY'
import json
d = json.load(open('facilitator/assets/exams/kcna/001/assessment.json'))
print(json.dumps({'answers': {q['id']: q['answer'] for q in d['questions']}}))
PY
body="$tmp/mcq-evaluate.json"
code=$(curl -sS -o "$body" -w '%{http_code}' -b "$jar3" \
  -H 'Content-Type: application/json' -d @"$tmp/mcq-answers.json" \
  "$BASE_URL/facilitator/api/v1/exams/$exam3/evaluate")
echo "evaluate kcna-001: HTTP $code $(cat "$body")"
[ "$code" = 200 ] || exit 1

body=$(wait_results "$exam3" "$jar3" kcna-001)
echo "result kcna-001: HTTP 200"
python3 - "$body" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))['data']
assert d['percentageScore'] == 100, d
assert d['rank'] == 'high', d
print(f"  score={d['percentageScore']}% rank={d['rank']} questions={len(d['evaluationResults'])}")
PY

terminate "$exam3" "$jar3" kcna-001
for i in $(seq 1 30); do
  count=$(admin_count)
  [ "$count" = 0 ] && break
  sleep 2
done
echo "sessions after MCQ cleanup=$count"
[ "$count" = 0 ]
created_exams=(); created_jars=(); test_sids=()

echo 'SMOKE TEST PASSED'
