#!/usr/bin/env bash
# Host preflight for CK-X. Fatal problems stop the deployment; warnings do not.
#
# Usage: bash scripts/preflight.sh
# Env:   ENV_FILE (default <repo>/.env), DOCKER_SOCKET, MULTISESSION_ENABLED,
#        MAX_SESSIONS, SESSION_SECRET, INTERNAL_TOKEN, HTTP_PROXY, HTTPS_PROXY,
#        CKX_NO_PROXY
set -uo pipefail

SCRIPT_DIR=${BASH_SOURCE[0]%/*}
[ "$SCRIPT_DIR" = "${BASH_SOURCE[0]}" ] && SCRIPT_DIR=.
ROOT=$SCRIPT_DIR/..
ENV_FILE=${ENV_FILE:-"$ROOT/.env"}

fatal=0
warn=0

ok() { printf '  [ok]   %s\n' "$1"; }
warning() { printf '  [warn] %s\n' "$1"; warn=$((warn + 1)); }
error() { printf '  [fail] %s\n' "$1" >&2; fatal=$((fatal + 1)); }

# Load .env without overriding variables already set in the environment, which
# matches Docker Compose precedence. Values are never printed.
load_env() {
  [ -f "$ENV_FILE" ] || return 0
  local line key value
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    case "$line" in ''|'#'*) continue ;; esac
    key=${line%%=*}
    value=${line#*=}
    case "$key" in *[!A-Za-z0-9_]*|'') continue ;; esac
    [ -n "${!key+x}" ] && continue
    value=${value#\"}; value=${value%\"}
    value=${value#\'}; value=${value%\'}
    export "$key=$value"
  done < "$ENV_FILE"
}

module_available() {
  local name=$1 builtin
  [ -d "/sys/module/$name" ] && return 0
  builtin="/lib/modules/$(uname -r)/modules.builtin"
  if [ -f "$builtin" ] && grep -q "/$name\.ko" "$builtin"; then
    return 0
  fi
  if command -v modinfo >/dev/null 2>&1 && modinfo -n "$name" >/dev/null 2>&1; then
    return 0
  fi
  return 1
}

port_in_use() {
  local port=$1
  if command -v ss >/dev/null 2>&1; then
    # No `grep -q`: with pipefail, grep closing the pipe early can surface
    # awk's SIGPIPE status and report the port as free.
    ss -ltn 2>/dev/null | awk '{print $4}' | grep ":$port$" >/dev/null 2>&1
  elif command -v lsof >/dev/null 2>&1; then
    lsof -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1
  else
    return 1
  fi
}

echo 'CK-X preflight'

load_env
MULTISESSION_ENABLED=${MULTISESSION_ENABLED:-false}
MAX_SESSIONS=${MAX_SESSIONS:-3}
SESSION_SECRET=${SESSION_SECRET:-}
INTERNAL_TOKEN=${INTERNAL_TOKEN:-}

# --- Docker ---------------------------------------------------------------
if command -v docker >/dev/null 2>&1; then
  ok 'docker CLI found'
else
  error 'docker CLI not found in PATH'
fi

if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  ok 'docker compose v2 found'
else
  error 'docker compose v2 plugin not found'
fi

if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
  ok 'Docker daemon reachable'
else
  error 'Docker daemon is not reachable (is it running and can this user access it?)'
fi

if [ -n "${DOCKER_HOST:-}" ]; then
  case "$DOCKER_HOST" in
    unix://*) socket_path=${DOCKER_HOST#unix://} ;;
    *)
      ok 'Docker host is remote; skipping local socket check'
      socket_path=''
      ;;
  esac
else
  socket_path=${DOCKER_SOCKET:-/var/run/docker.sock}
fi
if [ -n "$socket_path" ]; then
  if [ -S "$socket_path" ]; then
    if [ -r "$socket_path" ] && [ -w "$socket_path" ]; then
      ok "Docker socket is writable ($socket_path)"
    else
      error "Docker socket is not readable/writable by this user ($socket_path)"
    fi
  else
    error "Docker socket not found ($socket_path)"
  fi
fi

# --- Offline mode / Proxy -------------------------------------------------
CKX_OFFLINE=${CKX_OFFLINE:-false}
offline_bundle=${CKX_OFFLINE_HOST_DIR:-${CKX_OFFLINE_DIR:-}}
if [ "$CKX_OFFLINE" = "true" ]; then
  ok 'offline mode enabled (no image builds or pulls)'
  if [ -z "$offline_bundle" ]; then
    error 'CKX_OFFLINE_HOST_DIR must be the absolute path to the offline bundle when CKX_OFFLINE=true'
  elif [ ! -d "$offline_bundle" ]; then
    error "offline bundle directory not found ($offline_bundle)"
  else
    ok "offline bundle directory found ($offline_bundle)"
    if [ "${CKX_OFFLINE_VERIFIED:-}" = "true" ] && [ -f "$offline_bundle/manifest.json" ] && [ -f "$offline_bundle/SHA256SUMS" ]; then
      ok 'offline bundle verified by the deploy helper'
    elif [ -f "$ROOT/scripts/offline-bundle.sh" ] && bash "$ROOT/scripts/offline-bundle.sh" verify --bundle "$offline_bundle" >/dev/null 2>&1; then
      ok 'offline bundle files and checksums verified'
    else
      error "offline bundle verification failed (run: bash scripts/offline-bundle.sh verify --bundle '$offline_bundle')"
    fi
  fi
  host_platform="$(uname -s)/$(uname -m)"
  case "$host_platform" in
    Linux/x86_64|Linux/amd64) ok "offline host platform is $host_platform" ;;
    *) warning "offline bundles target Linux/amd64; detected $host_platform" ;;
  esac
  if [ -n "${HTTP_PROXY:-}${HTTPS_PROXY:-}${http_proxy:-}${https_proxy:-}" ]; then
    warning 'HTTP(S) proxy environment variables are present; offline stacks ignore proxies (deploy helpers clear them)'
  else
    ok 'no outbound proxy configured (offline mode)'
  fi
else
  if [ -n "${HTTP_PROXY:-}${HTTPS_PROXY:-}" ]; then
    ok 'HTTP(S) proxy configured for builds and containers'
    daemon_proxy=$(docker info --format '{{.HttpProxy}}{{.HttpsProxy}}' 2>/dev/null || true)
    if [ -n "$daemon_proxy" ]; then
      ok 'Docker daemon proxy is configured'
    else
      warning 'Docker daemon has no proxy configured; image pulls may fail (see docs/guides/proxy.md)'
    fi
    proxy_bypass=${CKX_NO_PROXY:-}
    if [ -n "$proxy_bypass" ]; then
      case ",$proxy_bypass," in
        *",docker-socket-proxy,"*) ok 'CKX_NO_PROXY includes the Docker socket proxy' ;;
        *) warning 'CKX_NO_PROXY is missing docker-socket-proxy; Docker CLI traffic may go through the proxy' ;;
      esac
    fi
  fi
fi

# --- Multisession secrets and kernel modules ------------------------------
modules=(vxlan br_netfilter xt_comment xt_multiport xt_addrtype)
host_linux=0
[ "$(uname -s)" = "Linux" ] && host_linux=1

if [ "$MULTISESSION_ENABLED" = "true" ]; then
  if [ "${#SESSION_SECRET}" -ge 32 ]; then
    ok 'SESSION_SECRET has at least 32 characters'
  else
    error 'SESSION_SECRET must be at least 32 characters when multisession is enabled'
  fi
  if [ "${#INTERNAL_TOKEN}" -ge 16 ]; then
    ok 'INTERNAL_TOKEN has at least 16 characters'
  else
    error 'INTERNAL_TOKEN must be at least 16 characters when multisession is enabled'
  fi
  if [ "$host_linux" = 1 ]; then
    for module in "${modules[@]}"; do
      if module_available "$module"; then
        ok "kernel module $module available"
      else
        error "kernel module $module is not available (nested k3s cannot start)"
      fi
    done
  else
    warning 'cannot inspect kernel modules from a non-Linux host; Docker Desktop must provide them'
  fi
elif [ "$host_linux" = 1 ]; then
  for module in "${modules[@]}"; do
    if ! module_available "$module"; then
      warning "kernel module $module is not available; multisession labs will not start"
    fi
  done
fi

# --- Host capacity --------------------------------------------------------
if port_in_use 30080; then
  warning 'TCP port 30080 is already in use; stop the existing stack before deploying'
else
  ok 'TCP port 30080 is free'
fi

if [ -r /proc/cpuinfo ]; then
  cpus=$(getconf _NPROCESSORS_ONLN 2>/dev/null || grep -c '^processor' /proc/cpuinfo)
else
  cpus=0
fi
cpus=${cpus:-0}
if [ -r /proc/meminfo ]; then
  mem_gb=$(awk '/^MemTotal:/ {printf "%d", $2 / 1024 / 1024}' /proc/meminfo)
else
  mem_gb=0
fi
mem_gb=${mem_gb:-0}
required_cpu=$(awk -v n="$MAX_SESSIONS" 'BEGIN { printf "%.1f", n * 2.5 }')
required_mem=$((MAX_SESSIONS * 5))
if [ "$cpus" -gt 0 ] && awk -v a="$cpus" -v b="$required_cpu" 'BEGIN { exit !(a < b) }'; then
  warning "only $cpus CPUs detected; MAX_SESSIONS=$MAX_SESSIONS suggests $required_cpu"
else
  ok "$cpus CPUs detected"
fi
if [ "$mem_gb" -gt 0 ] && [ "$mem_gb" -lt "$required_mem" ]; then
  warning "only ${mem_gb}GB RAM detected; MAX_SESSIONS=$MAX_SESSIONS suggests ${required_mem}GB"
else
  ok "${mem_gb}GB RAM detected"
fi

echo
if [ "$fatal" -gt 0 ]; then
  echo "Preflight failed: $fatal fatal problem(s), $warn warning(s)." >&2
  exit 1
fi
echo "Preflight passed with $warn warning(s)."
