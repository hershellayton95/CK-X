#!/bin/bash
# Jumphost container entrypoint.
#
# SSH sessions do not inherit the container environment, so persist the values
# the exam scripts need into /etc/ckx-env. prepare-exam-env/cleanup-exam-env
# source that file in every SSH session. %q keeps tokens with shell
# metacharacters safe.
set -u

{
  printf 'CLUSTER_NAME=%q\n' "${CLUSTER_NAME:-cluster}"
  printf 'FACILITATOR_URL=%q\n' "${FACILITATOR_URL:-http://facilitator:3000}"
  printf 'INTERNAL_TOKEN=%q\n' "${INTERNAL_TOKEN:-}"
} > /etc/ckx-env
chmod 600 /etc/ckx-env

# Persist outbound proxy settings for login shells and SSH scripts. Values are
# only written when a proxy is configured so direct-network installs stay clean.
proxy_file=/etc/ckx-proxy-env
: > "$proxy_file"
if [ -n "${HTTP_PROXY:-}${HTTPS_PROXY:-}${http_proxy:-}${https_proxy:-}" ]; then
  {
    printf 'export HTTP_PROXY=%q\n' "${HTTP_PROXY:-${http_proxy:-}}"
    printf 'export HTTPS_PROXY=%q\n' "${HTTPS_PROXY:-${https_proxy:-}}"
    printf 'export http_proxy=%q\n' "${http_proxy:-${HTTP_PROXY:-}}"
    printf 'export https_proxy=%q\n' "${https_proxy:-${HTTPS_PROXY:-}}"
    printf 'export NO_PROXY=%q\n' "${NO_PROXY:-${no_proxy:-}}"
    printf 'export no_proxy=%q\n' "${no_proxy:-${NO_PROXY:-}}"
  } > "$proxy_file"
fi
chmod 644 "$proxy_file"
mkdir -p /etc/profile.d
printf 'if [ -f /etc/ckx-proxy-env ]; then . /etc/ckx-proxy-env; fi\n' > /etc/profile.d/ckx-proxy.sh
chmod 644 /etc/profile.d/ckx-proxy.sh

# Persist offline mode settings for candidate login shells, prepare/cleanup
# scripts and lab setup scripts. Only written when offline mode is enabled.
offline_file=/etc/ckx-offline-env
OFFLINE_DIR="${CKX_OFFLINE_DIR:-/opt/ckx-offline}"
OFFLINE_REGISTRY="${CKX_OFFLINE_REGISTRY:-offline-registry:5000}"
if [ "${CKX_OFFLINE:-}" = "true" ]; then
  {
    printf 'export CKX_OFFLINE=%q\n' "true"
    printf 'export CKX_OFFLINE_DIR=%q\n' "$OFFLINE_DIR"
    printf 'export CKX_OFFLINE_REGISTRY=%q\n' "$OFFLINE_REGISTRY"
  } > "$offline_file"
else
  : > "$offline_file"
fi
chmod 644 "$offline_file"
printf 'if [ -f /etc/ckx-offline-env ]; then . /etc/ckx-offline-env; fi\n' > /etc/profile.d/ckx-offline.sh
chmod 644 /etc/profile.d/ckx-offline.sh

if [ "${CKX_OFFLINE:-}" = "true" ]; then
  # Install the offline Helm wrapper over the real Helm binary. It resolves
  # Bitnami/JetStack/OCI chart names to the mounted bundle and fabricates repo
  # metadata without network access.
  if [ -x "$OFFLINE_DIR/bin/helm" ]; then
    if [ ! -x /usr/local/bin/helm.real ]; then
      for candidate in /usr/local/bin/helm /usr/bin/helm; do
        if [ -x "$candidate" ] && ! grep -q 'Offline Helm wrapper' "$candidate" 2>/dev/null; then
          mv "$candidate" /usr/local/bin/helm.real
          break
        fi
      done
    fi
    if [ -x /usr/local/bin/helm.real ]; then
      install -m 0755 "$OFFLINE_DIR/bin/helm" /usr/local/bin/helm
    fi
  fi
  # Legacy docker-compose binary used by the Docker speed-run lab (Q11).
  if [ -x "$OFFLINE_DIR/bin/docker-compose-linux-x86_64" ]; then
    install -m 0755 "$OFFLINE_DIR/bin/docker-compose-linux-x86_64" /usr/local/bin/docker-compose
  fi
  # Docker CLI wrapper: serves the cached nginx:1.21.0 manifest for
  # `docker manifest inspect` (the real CLI bypasses daemon registry mirrors)
  # and delegates every other command to the real Docker binary.
  if [ -x "$OFFLINE_DIR/bin/docker" ]; then
    if [ -x /usr/local/bin/docker ] && [ ! -e /usr/local/bin/docker.real ] \
      && ! grep -q 'Offline Docker CLI wrapper' /usr/local/bin/docker 2>/dev/null; then
      mv /usr/local/bin/docker /usr/local/bin/docker.real
    fi
    if [ -x /usr/local/bin/docker.real ] || [ -x /usr/bin/docker ]; then
      install -m 0755 "$OFFLINE_DIR/bin/docker" /usr/local/bin/docker
    fi
  fi
fi

# Configure the jumphost's own Docker daemon to use the bundle registry mirror
# before starting dockerd, so candidate docker pulls and Dockerfile FROM lines
# work without internet access.
if [ "${CKX_OFFLINE:-}" = "true" ]; then
  OFFLINE_REGISTRY_HOST="${OFFLINE_REGISTRY%%:*}"
  OFFLINE_REGISTRY_PORT="${OFFLINE_REGISTRY##*:}"
  [ "$OFFLINE_REGISTRY_PORT" = "$OFFLINE_REGISTRY" ] && OFFLINE_REGISTRY_PORT=5000
  OFFLINE_REGISTRY_IP=''
  for attempt in $(seq 1 30); do
    OFFLINE_REGISTRY_IP=$(getent hosts "$OFFLINE_REGISTRY_HOST" 2>/dev/null | awk '{print $1; exit}')
    [ -n "$OFFLINE_REGISTRY_IP" ] && break
    sleep 1
  done
  if [ -n "$OFFLINE_REGISTRY_IP" ]; then
    REGISTRY_ENDPOINT="${OFFLINE_REGISTRY_IP}:${OFFLINE_REGISTRY_PORT}"
    REGISTRY_MIRROR="http://${REGISTRY_ENDPOINT}"
    mkdir -p /etc/docker
    if [ -s /etc/docker/daemon.json ] && command -v jq >/dev/null 2>&1; then
      jq --arg mirror "$REGISTRY_MIRROR" --arg insecure "$REGISTRY_ENDPOINT" \
        '. + {
          "registry-mirrors": (((."registry-mirrors" // []) + [$mirror]) | unique),
          "insecure-registries": (((."insecure-registries" // []) + [$insecure]) | unique)
        }' /etc/docker/daemon.json > /etc/docker/daemon.json.ckx.tmp \
        && mv /etc/docker/daemon.json.ckx.tmp /etc/docker/daemon.json
    else
      printf '{"registry-mirrors":["%s"],"insecure-registries":["%s"]}\n' \
        "$REGISTRY_MIRROR" "$REGISTRY_ENDPOINT" > /etc/docker/daemon.json
    fi
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] Offline Docker registry mirror: $REGISTRY_MIRROR"
  else
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [WARN] Could not resolve offline registry '$OFFLINE_REGISTRY_HOST'" >&2
  fi
fi

service ssh start
dockerd &

if [ "${CKX_OFFLINE:-}" = "true" ]; then
  # Wait for dockerd, then preload the jumphost and workload image archives.
  # setup scripts can already pull through the local mirror if they start
  # before this finishes, so loading is an optimization and supports local
  # FROM/docker run without contacting any registry.
  for attempt in $(seq 1 60); do
    if docker info >/dev/null 2>&1; then
      for name in jumphost workloads; do
        archive="$OFFLINE_DIR/images/${name}-images.tar"
        if [ -f "$archive" ]; then
          if docker load -i "$archive" >/dev/null 2>&1; then
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] Loaded offline $(basename "$archive")"
          else
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] [WARN] Could not load $archive" >&2
          fi
        fi
      done
      break
    fi
    sleep 2
  done
fi

tail -f /dev/null
