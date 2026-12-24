#!/usr/bin/env bash
# CK-X Docker Compose deployment helper.
#
# Runs host preflight, builds the stack, waits for health, then prints the
# browser URL. Safe on headless hosts: it only opens a browser when a desktop
# session and opener are available.
set -e

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[0;33m'; BLUE='\033[0;34m'
PURPLE='\033[0;35m'; CYAN='\033[0;36m'; GRAY='\033[0;90m'; BOLD='\033[1m'; NC='\033[0m'
CHECK="${GREEN}[ok]${NC}"; CROSS="${RED}[fail]${NC}"; INFO="${BLUE}[info]${NC}"
WARN="${YELLOW}[warn]${NC}"; ARROW="${CYAN}->${NC}"; STAR="${PURPLE}*${NC}"

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
cd "$ROOT_DIR"
SCRIPT_START_TIME=$(date +%s)

print_timestamp() { echo -e "${GRAY}[$(date '+%Y-%m-%d %H:%M:%S')]${NC} $1"; }
print_header() {
  local title=$1 side
  side=$(printf '%*s' 34 | tr ' ' '=')
  echo -e "\n${BOLD}${PURPLE}${side}${NC} ${BOLD}${CYAN}${title}${NC} ${BOLD}${PURPLE}${side}${NC}\n"
}
print_success() { print_timestamp "${CHECK} ${GREEN}$1${NC}"; }
print_info() { print_timestamp "${INFO} $1"; }
print_warning() { print_timestamp "${WARN} ${YELLOW}$1${NC}"; }
print_error() { print_timestamp "${CROSS} ${RED}$1${NC}" >&2; }
print_progress() { echo -e "  ${ARROW} ${GRAY}$1${NC}"; }
handle_error() { print_error "Deployment failed at line $1"; exit 1; }
trap 'handle_error $LINENO' ERR

usage() {
  cat <<'EOF'
Usage: ./compose-deploy.sh [--offline --bundle <dir>] [--skip-preflight]

  --offline           Deploy from an air-gapped offline bundle (no build/pull)
  --bundle, -b <dir>  Offline bundle directory (implies --offline)
  --skip-preflight    Skip scripts/preflight.sh (not recommended)
  -h, --help          Show this help
EOF
}

SKIP_PREFLIGHT=0
OFFLINE=false
BUNDLE_DIR="${CKX_OFFLINE_BUNDLE:-}"
if [ "${CKX_OFFLINE:-false}" = "true" ]; then
  OFFLINE=true
fi
while [ $# -gt 0 ]; do
  case "$1" in
    --skip-preflight) SKIP_PREFLIGHT=1; shift ;;
    --offline) OFFLINE=true; shift ;;
    --bundle|-b)
      if [ $# -lt 2 ] || [ -z "$2" ]; then
        print_error "--bundle requires a directory"
        usage >&2
        exit 2
      fi
      BUNDLE_DIR=$2
      OFFLINE=true
      shift 2
      ;;
    --bundle=*)
      BUNDLE_DIR=${1#*=}
      if [ -z "$BUNDLE_DIR" ]; then
        print_error "--bundle requires a directory"
        usage >&2
        exit 2
      fi
      OFFLINE=true
      shift
      ;;
    -h|--help) usage; exit 0 ;;
    *) print_error "Unknown option: $1"; usage >&2; exit 2 ;;
  esac
done

elapsed_time() {
  local elapsed=$(( $(date +%s) - SCRIPT_START_TIME ))
  echo "$((elapsed / 60))m $((elapsed % 60))s"
}

manifest_field() {
  local key=$1 file=$BUNDLE_DIR/manifest.json
  sed -n 's/.*"'"$key"'"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$file" | head -n 1
}

COMPOSE_FILES=(-f "$ROOT_DIR/docker-compose.yaml")
if [ "$OFFLINE" = "true" ]; then
  if [ -z "$BUNDLE_DIR" ]; then
    print_error "--offline requires --bundle <dir>"
    exit 2
  fi
  if [ ! -d "$BUNDLE_DIR" ]; then
    print_error "Offline bundle directory not found: $BUNDLE_DIR"
    exit 1
  fi
  BUNDLE_DIR=$(cd "$BUNDLE_DIR" && pwd)
  if ! bash "$ROOT_DIR/scripts/offline-bundle.sh" verify --bundle "$BUNDLE_DIR"; then
    print_error "Offline bundle verification failed"
    exit 1
  fi
  OFFLINE_VERSION=$(manifest_field ckxVersion)
  OFFLINE_REGISTRY=$(manifest_field registry)
  if [ -z "$OFFLINE_VERSION" ] || [ -z "$OFFLINE_REGISTRY" ]; then
    print_error "Offline bundle manifest is missing ckxVersion or registry"
    exit 1
  fi
  export CKX_OFFLINE=true
  export CKX_OFFLINE_HOST_DIR="$BUNDLE_DIR"
  export CKX_OFFLINE_REGISTRY="${CKX_OFFLINE_REGISTRY:-offline-registry:5000}"
  export CKX_OFFLINE_VERIFIED=true
  export CKX_REGISTRY="$OFFLINE_REGISTRY"
  export SESSION_IMAGE_TAG="$OFFLINE_VERSION"
  # Offline stacks are direct-only; clear proxy env so values from the shell
  # or repo .env cannot leak into container environments.
  export HTTP_PROXY='' HTTPS_PROXY='' http_proxy='' https_proxy='' NO_PROXY='' no_proxy=''
  COMPOSE_FILES+=(-f "$ROOT_DIR/docker-compose.offline.yaml")
fi

compose() {
  docker compose "${COMPOSE_FILES[@]}" "$@"
}

detect_host_ip() {
  local ip=''
  if command -v hostname >/dev/null 2>&1; then
    ip=$(hostname -I 2>/dev/null | awk '{print $1}')
  fi
  if [ -z "$ip" ] && command -v ipconfig >/dev/null 2>&1; then
    ip=$(ipconfig getifaddr en0 2>/dev/null || true)
  fi
  echo "${ip:-localhost}"
}

open_browser() {
  local url=$1
  if [ "$(uname -s)" = "Darwin" ]; then
    open "$url" || true
  elif [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] && command -v xdg-open >/dev/null 2>&1; then
    xdg-open "$url" >/dev/null 2>&1 || true
  else
    print_info "Open $url in a browser"
  fi
}

wait_for_http() {
  local url=$1 tries=${2:-30} service=${3:-} internal=${4:-} i
  for i in $(seq 1 "$tries"); do
    if command -v curl >/dev/null 2>&1; then
      curl --noproxy '*' -fsS --max-time 5 -o /dev/null "$url" && return 0
    elif [ -n "$service" ]; then
      compose exec -T "$service" wget -q -O /dev/null "$internal" 2>/dev/null && return 0
    fi
    sleep 2
  done
  return 1
}

print_header "CK-X DEPLOYMENT"
print_info "Repository: $ROOT_DIR"

if [ "$SKIP_PREFLIGHT" = 1 ]; then
  print_warning "Skipping host preflight (--skip-preflight)"
else
  print_header "HOST PREFLIGHT"
  if bash "$ROOT_DIR/scripts/preflight.sh"; then
    print_success "Preflight passed"
  else
    print_error "Preflight failed; fix the fatal items above or pass --skip-preflight"
    exit 1
  fi
fi

if [ "$OFFLINE" = "true" ]; then
  print_header "OFFLINE IMAGE LOADING"
  print_progress "Loading host images from $BUNDLE_DIR/images/host-images.tar..."
  if ! docker load -i "$BUNDLE_DIR/images/host-images.tar" >/dev/null; then
    print_error "Failed to load host images from offline bundle"
    exit 1
  fi
  print_success "Host images loaded (cluster/jumphost/workload images load inside their containers)"

  print_header "DOCKER COMPOSE DEPLOYMENT"
  print_progress "Starting services offline (no build, no pull)..."
  compose up -d --wait --remove-orphans --no-build --pull never
  print_success "All services are running"
else
  print_header "DOCKER IMAGE BUILDING"
  print_progress "Building images with Docker Compose..."
  compose build
  print_success "Images built"

  print_header "DOCKER COMPOSE DEPLOYMENT"
  print_progress "Starting services and waiting for health checks..."
  compose up -d --wait --remove-orphans
  print_success "All services are running"
fi

print_header "SERVICE AVAILABILITY CHECK"
print_progress "Checking readiness endpoints..."
if wait_for_http "http://localhost:30080/nginx-health" 30 nginx "http://localhost/nginx-health"; then
  print_success "nginx is serving"
else
  print_warning "nginx did not answer /nginx-health"
fi
if wait_for_http "http://localhost:30080/health" 30 facilitator "http://localhost:3000/api/v1/health"; then
  print_success "facilitator readiness is healthy (Redis + Docker)"
else
  print_warning "facilitator /health is not healthy yet; check docker compose logs facilitator"
fi

if compose exec -T k8s-api-server k3d version 2>/dev/null \
    | grep -q 'k3d version'; then
  print_success "k3d runtime is available (clusters are created per lab)"
else
  print_warning "k3d is not runnable in k8s-api-server; check docker compose logs k8s-api-server"
fi

HOST_IP=$(detect_host_ip)
print_header "DEPLOYMENT SUMMARY"
echo -e "${STAR} ${GREEN}Deployment completed.${NC}"
echo -e "${INFO} Elapsed: ${YELLOW}$(elapsed_time)${NC}"
echo -e "${INFO} URL:     ${BOLD}http://${HOST_IP}:30080${NC}"
print_info "Only nginx is published; VNC, jumphost, and cluster APIs stay internal."
print_info "Full readiness: http://${HOST_IP}:30080/health  |  nginx liveness: /nginx-health"
open_browser "http://${HOST_IP}:30080"

print_header "HELPFUL COMMANDS"
if [ "$OFFLINE" = "true" ]; then
  echo -e "${CYAN}Export env:${NC}      export CKX_OFFLINE=true CKX_OFFLINE_HOST_DIR=$BUNDLE_DIR CKX_OFFLINE_REGISTRY=${CKX_OFFLINE_REGISTRY:-offline-registry:5000} CKX_REGISTRY=$OFFLINE_REGISTRY SESSION_IMAGE_TAG=$OFFLINE_VERSION"
  echo -e "${CYAN}Offline compose:${NC} docker compose -f docker-compose.yaml -f docker-compose.offline.yaml <cmd>"
  echo -e "${CYAN}Stop:${NC}            docker compose -f docker-compose.yaml -f docker-compose.offline.yaml down"
  echo -e "${CYAN}Reset all state:${NC} docker compose -f docker-compose.yaml -f docker-compose.offline.yaml down -v --remove-orphans"
  echo -e "${CYAN}Restart:${NC}         docker compose -f docker-compose.yaml -f docker-compose.offline.yaml restart"
  echo -e "${CYAN}Logs:${NC}            docker compose -f docker-compose.yaml -f docker-compose.offline.yaml logs -f"
else
  echo -e "${CYAN}Stop:${NC}            docker compose down"
  echo -e "${CYAN}Reset all state:${NC} docker compose down -v --remove-orphans"
  echo -e "${CYAN}Restart:${NC}         docker compose restart"
  echo -e "${CYAN}Logs:${NC}            docker compose logs -f"
fi
echo -e "${CYAN}E2E smoke:${NC}       bash tests/e2e/multisession-smoke.sh"
echo -e "${CYAN}Preflight:${NC}       bash scripts/preflight.sh"
