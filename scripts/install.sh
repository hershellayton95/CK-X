#!/bin/bash
set -e

# Color codes for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

DEFAULT_REGISTRY="ghcr.io/hershellayton95"
# Keep in sync with x-proxy-env in docker-compose.yaml.
DEFAULT_NO_PROXY="localhost,127.0.0.1,::1,redis,facilitator,webapp,nginx,jumphost,k8s-api-server,r500.gateway,remote-terminal,remote-desktop,docker-socket-proxy,ckx-facilitator,host.docker.internal,gateway.docker.internal,.local"
SELECTED_VERSION="${CKX_VERSION:-${SESSION_IMAGE_TAG:-}}"
SELECTED_REGISTRY="$DEFAULT_REGISTRY"
SELECTED_HTTP_PROXY="${HTTP_PROXY:-${http_proxy:-}}"
SELECTED_HTTPS_PROXY="${HTTPS_PROXY:-${https_proxy:-}}"
SELECTED_NO_PROXY="${CKX_NO_PROXY:-}"
SELECTED_OFFLINE="${CKX_OFFLINE:-false}"
OFFLINE_BUNDLE_DIR="${CKX_OFFLINE_BUNDLE:-}"
EXPLICIT_VERSION=0

usage() {
    cat <<'EOF'
Usage: install.sh [--version <tag>] [--proxy <url>]
                  [--http-proxy <url>] [--https-proxy <url>] [--no-proxy <list>]
                  [--offline --bundle <dir>]

  --version, -v <tag>  Image tag to install (latest, dev, or a release tag)
  --proxy <url>        Use the same proxy for HTTP and HTTPS
  --http-proxy <url>   HTTP proxy (defaults to HTTP_PROXY)
  --https-proxy <url>  HTTPS proxy (defaults to HTTPS_PROXY)
  --no-proxy <list>    Proxy bypass list (defaults to CKX_NO_PROXY)
  --offline            Install from an offline bundle; no builds or pulls
  --bundle, -b <dir>   Offline bundle directory (implies --offline)
  -h, --help           Show this help

With no --version, prompts interactively when a terminal is available and
defaults to latest otherwise. Proxy settings are exported for this run and
written to .env for Docker Compose builds and containers. Offline mode reads
the image version and registry from the bundle manifest and skips all network
access.
EOF
}

parse_args() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --version|-v)
                if [ $# -lt 2 ] || [ -z "$2" ]; then
                    echo -e "${RED}✗ --version requires an image tag${NC}" >&2
                    usage >&2
                    exit 2
                fi
                SELECTED_VERSION="$2"
                EXPLICIT_VERSION=1
                shift 2
                ;;
            --version=*)
                SELECTED_VERSION="${1#*=}"
                EXPLICIT_VERSION=1
                shift
                ;;
            --proxy|--http-proxy|--https-proxy|--no-proxy)
                if [ $# -lt 2 ] || [ -z "$2" ]; then
                    echo -e "${RED}✗ $1 requires a value${NC}" >&2
                    usage >&2
                    exit 2
                fi
                case "$1" in
                    --proxy)
                        SELECTED_HTTP_PROXY="$2"
                        SELECTED_HTTPS_PROXY="$2"
                        ;;
                    --http-proxy) SELECTED_HTTP_PROXY="$2" ;;
                    --https-proxy) SELECTED_HTTPS_PROXY="$2" ;;
                    --no-proxy) SELECTED_NO_PROXY="$2" ;;
                esac
                shift 2
                ;;
            --proxy=*)
                SELECTED_HTTP_PROXY="${1#*=}"
                SELECTED_HTTPS_PROXY="${1#*=}"
                shift
                ;;
            --http-proxy=*) SELECTED_HTTP_PROXY="${1#*=}"; shift ;;
            --https-proxy=*) SELECTED_HTTPS_PROXY="${1#*=}"; shift ;;
            --no-proxy=*) SELECTED_NO_PROXY="${1#*=}"; shift ;;
            --offline)
                SELECTED_OFFLINE="true"
                shift
                ;;
            --bundle|-b)
                if [ $# -lt 2 ] || [ -z "$2" ]; then
                    echo -e "${RED}✗ $1 requires a bundle directory${NC}" >&2
                    usage >&2
                    exit 2
                fi
                OFFLINE_BUNDLE_DIR="$2"
                SELECTED_OFFLINE="true"
                shift 2
                ;;
            --bundle=*)
                OFFLINE_BUNDLE_DIR="${1#*=}"
                [ -n "$OFFLINE_BUNDLE_DIR" ] || {
                    echo -e "${RED}✗ --bundle requires a bundle directory${NC}" >&2
                    usage >&2
                    exit 2
                }
                SELECTED_OFFLINE="true"
                shift
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            *)
                echo -e "${RED}✗ Unknown option: $1${NC}" >&2
                usage >&2
                exit 2
                ;;
        esac
    done
}

validate_version() {
    local version="$1"
    if [[ ! "$version" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]{0,127}$ ]]; then
        echo -e "${RED}✗ Invalid image version: ${version}${NC}" >&2
        echo -e "${YELLOW}Use a valid container tag such as latest, dev, or 1.1.11.${NC}" >&2
        return 1
    fi
}

choose_version() {
    if [ -n "$SELECTED_VERSION" ]; then
        validate_version "$SELECTED_VERSION" || exit 1
        echo -e "${GREEN}✓ Using CK-X image version: ${SELECTED_VERSION}${NC}"
        return
    fi

    if [ ! -r /dev/tty ] || ! (: </dev/tty) 2>/dev/null; then
        SELECTED_VERSION="latest"
        echo -e "${YELLOW}No terminal available; using image version: ${SELECTED_VERSION}${NC}"
        return
    fi

    echo -e "${BLUE}Select CK-X Image Version${NC}"
    echo -e "${CYAN}==============================================================${NC}"
    echo -e "  ${GREEN}1)${NC} latest  - latest published stable release"
    echo -e "  ${GREEN}2)${NC} dev     - latest build from the master branch"
    echo -e "  ${GREEN}3)${NC} custom  - enter a specific tag (for example 1.1.11)"

    local choice custom
    printf '%s' "Choice [1]: " >&2
    IFS= read -r choice </dev/tty || choice=""
    choice="${choice:-1}"

    case "$choice" in
        1|latest)
            SELECTED_VERSION="latest"
            ;;
        2|dev)
            SELECTED_VERSION="dev"
            ;;
        3|custom)
            printf '%s' "Image tag: " >&2
            IFS= read -r custom </dev/tty || custom=""
            validate_version "$custom" || exit 1
            SELECTED_VERSION="$custom"
            ;;
        *)
            validate_version "$choice" || exit 1
            SELECTED_VERSION="$choice"
            ;;
    esac

    echo -e "${GREEN}✓ Using CK-X image version: ${SELECTED_VERSION}${NC}"
}

merge_no_proxy() {
    local value="$1"
    if [ -z "$value" ]; then
        printf '%s' "$DEFAULT_NO_PROXY"
    elif [[ "$value" == *"$DEFAULT_NO_PROXY"* ]]; then
        printf '%s' "$value"
    else
        printf '%s,%s' "$value" "$DEFAULT_NO_PROXY"
    fi
}

apply_proxy_env() {
    if [ "$SELECTED_OFFLINE" = "true" ]; then
        # Offline stacks talk only to the local registry and cluster networks.
        unset HTTP_PROXY HTTPS_PROXY http_proxy https_proxy NO_PROXY no_proxy CKX_NO_PROXY
        SELECTED_HTTP_PROXY=''
        SELECTED_HTTPS_PROXY=''
        SELECTED_NO_PROXY=''
        return 0
    fi
    if [ -n "$SELECTED_HTTP_PROXY" ]; then
        export HTTP_PROXY="$SELECTED_HTTP_PROXY" http_proxy="$SELECTED_HTTP_PROXY"
    fi
    if [ -n "$SELECTED_HTTPS_PROXY" ]; then
        export HTTPS_PROXY="$SELECTED_HTTPS_PROXY" https_proxy="$SELECTED_HTTPS_PROXY"
    fi
    if [ -z "$SELECTED_NO_PROXY" ] && [ -n "$SELECTED_HTTP_PROXY$SELECTED_HTTPS_PROXY" ]; then
        SELECTED_NO_PROXY="${NO_PROXY:-${no_proxy:-}}"
    fi
    if [ -n "$SELECTED_NO_PROXY" ]; then
        SELECTED_NO_PROXY=$(merge_no_proxy "$SELECTED_NO_PROXY")
        export CKX_NO_PROXY="$SELECTED_NO_PROXY" NO_PROXY="$SELECTED_NO_PROXY" no_proxy="$SELECTED_NO_PROXY"
    fi
}

write_env_file() {
    local version="$1" env_file=".env" tmp
    local http_proxy="$SELECTED_HTTP_PROXY" https_proxy="$SELECTED_HTTPS_PROXY"
    local no_proxy="$SELECTED_NO_PROXY" existing_no_proxy=''

    if [ "$SELECTED_OFFLINE" = "true" ]; then
        # Offline stacks must not inherit stale proxy settings: the local
        # registry and cluster networks are direct-only.
        tmp=$(mktemp)
        if [ -f "$env_file" ]; then
            awk '!/^CKX_REGISTRY=/ && !/^SESSION_IMAGE_TAG=/ &&
                !/^CKX_OFFLINE=/ && !/^CKX_OFFLINE_HOST_DIR=/ &&
                !/^CKX_OFFLINE_REGISTRY=/ && !/^COMPOSE_FILE=/ &&
                !/^(HTTP_PROXY|HTTPS_PROXY|NO_PROXY|http_proxy|https_proxy|no_proxy|CKX_NO_PROXY)=/'                 "$env_file" > "$tmp"
        fi
        {
            printf 'CKX_REGISTRY=%s\n' "$SELECTED_REGISTRY"
            printf 'SESSION_IMAGE_TAG=%s\n' "$version"
            printf 'CKX_OFFLINE=true\n'
            printf 'CKX_OFFLINE_HOST_DIR=%s\n' "$OFFLINE_BUNDLE_DIR"
            printf 'CKX_OFFLINE_REGISTRY=offline-registry:5000\n'
            printf 'COMPOSE_FILE=docker-compose.yml:docker-compose.offline.yml\n'
        } >> "$tmp"
        mv "$tmp" "$env_file"
        chmod 600 "$env_file" 2>/dev/null || true
        return 0
    fi

    if [ -f "$env_file" ]; then
        existing_no_proxy=$(awk -F= '/^CKX_NO_PROXY=/{sub(/^CKX_NO_PROXY=/, ""); print; exit}' "$env_file")
        if [ -z "$no_proxy" ] && [ -n "$existing_no_proxy" ]; then
            no_proxy="$existing_no_proxy"
        fi
    fi

    if [ -n "$http_proxy$https_proxy" ]; then
        no_proxy=$(merge_no_proxy "${no_proxy:-${NO_PROXY:-}}")
    elif [ -n "$no_proxy" ]; then
        no_proxy=$(merge_no_proxy "$no_proxy")
    fi

    tmp=$(mktemp)
    if [ -f "$env_file" ]; then
        awk -v hp="$http_proxy" -v sp="$https_proxy" -v np="$no_proxy" '
            !/^CKX_REGISTRY=/ && !/^SESSION_IMAGE_TAG=/ && !/^COMPOSE_FILE=/ &&
            !/^CKX_OFFLINE=/ && !/^CKX_OFFLINE_HOST_DIR=/ && !/^CKX_OFFLINE_REGISTRY=/ &&
            (hp == "" || !/^HTTP_PROXY=/) &&
            (sp == "" || !/^HTTPS_PROXY=/) &&
            (np == "" || !/^CKX_NO_PROXY=/) &&
            (hp == "" || !/^http_proxy=/) &&
            (sp == "" || !/^https_proxy=/)
        ' "$env_file" > "$tmp"
    fi
    {
        printf 'CKX_REGISTRY=%s\n' "$SELECTED_REGISTRY"
        printf 'SESSION_IMAGE_TAG=%s\n' "$version"
        [ -n "$http_proxy" ] && printf 'HTTP_PROXY=%s\n' "$http_proxy"
        [ -n "$https_proxy" ] && printf 'HTTPS_PROXY=%s\n' "$https_proxy"
        [ -n "$no_proxy" ] && printf 'CKX_NO_PROXY=%s\n' "$no_proxy"
    } >> "$tmp"
    mv "$tmp" "$env_file"
    chmod 600 "$env_file" 2>/dev/null || true
}

manifest_field() {
    local key="$1" file="$OFFLINE_BUNDLE_DIR/manifest.json"
    sed -n 's/.*"'"$key"'"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$file" | head -n 1
}

verify_offline_bundle() {
    [ -n "$OFFLINE_BUNDLE_DIR" ] || {
        echo -e "${RED}✗ --offline requires --bundle <dir>${NC}" >&2
        exit 2
    }
    [ -d "$OFFLINE_BUNDLE_DIR" ] || {
        echo -e "${RED}✗ Offline bundle directory not found: ${OFFLINE_BUNDLE_DIR}${NC}" >&2
        exit 1
    }
    OFFLINE_BUNDLE_DIR=$(cd "$OFFLINE_BUNDLE_DIR" && pwd)
    local required=(
        manifest.json
        images/host-images.tar
        images/cluster-images.tar
        images/jumphost-images.tar
        images/workloads-images.tar
        helm/index.yaml
        helm/jetstack-index.yaml
        helm/charts/nginx-25.2.22.tgz
        helm/charts/redis-28.3.20.tgz
        helm/charts/cert-manager-v1.22.0.tgz
        helm/charts/nginx-gateway-fabric-1.6.0.tgz
        manifests/metrics-server-components.yaml
        manifests/gateway-api-v0.8.0-standard-install.yaml
        manifests/gateway-api-v1.2.1-standard-install.yaml
        manifests/docker-nginx-1.21.0-manifest.json
        docs-site/docs/home/index.html
        bin/helm
        bin/docker
        bin/docker-compose-linux-x86_64
        compose/docker-compose.yaml
        compose/docker-compose.offline.yaml
        compose/docker-compose.session.yaml
        compose/docker-compose.session.offline.yaml
        registry/docker/registry/v2
        SHA256SUMS
    )
    local rel
    for rel in "${required[@]}"; do
        [ -e "$OFFLINE_BUNDLE_DIR/$rel" ] || {
            echo -e "${RED}✗ Offline bundle is missing required path: ${rel}${NC}" >&2
            exit 1
        }
    done
    for rel in bin/helm bin/docker bin/docker-compose-linux-x86_64; do
        [ -x "$OFFLINE_BUNDLE_DIR/$rel" ] || {
            echo -e "${RED}✗ Offline bundle binary is not executable: ${rel}${NC}" >&2
            exit 1
        }
    done
    if command -v sha256sum >/dev/null 2>&1; then
        if ! (cd "$OFFLINE_BUNDLE_DIR" && sha256sum -c SHA256SUMS >/dev/null); then
            echo -e "${RED}✗ Offline bundle checksum verification failed${NC}" >&2
            exit 1
        fi
    else
        echo -e "${YELLOW}⚠ sha256sum not found; skipping bundle checksum verification${NC}" >&2
    fi
    echo -e "${GREEN}✓ Offline bundle verified: ${OFFLINE_BUNDLE_DIR}${NC}"
}

# ASCII Art and Description
print_header() {
    echo -e "${BLUE}"
    echo "░█████╗░██╗░░██╗░░░░░░██╗░░██╗  ░██████╗██╗███╗░░░███╗██╗░░░██╗██╗░░░░░░█████╗░████████╗░█████╗░██████╗░"
    echo "██╔══██╗██║░██╔╝░░░░░░╚██╗██╔╝  ██╔════╝██║████╗░████║██║░░░██║██║░░░░░██╔══██╗╚══██╔══╝██╔══██╗██╔══██╗"
    echo "██║░░╚═╝█████═╝░█████╗░╚███╔╝░  ╚█████╗░██║██╔████╔██║██║░░░██║██║░░░░░███████║░░░██║░░░██║░░██║██████╔╝" 
    echo "██║░░██╗██╔═██╗░╚════╝░██╔██╗░  ░╚═══██╗██║██║╚██╔╝██║██║░░░██║██║░░░░░██╔══██║░░░██║░░░██║░░██║██╔══██╗"
    echo "╚█████╔╝██║░╚██╗░░░░░░██╔╝╚██╗  ██████╔╝██║██║░╚═╝░██║╚██████╔╝███████╗██║░░██║░░░██║░░░╚█████╔╝██║░░██║"
    echo "░╚════╝░╚═╝░░╚═╝░░░░░░╚═╝░░╚═╝  ╚═════╝░╚═╝╚═╝░░░░░╚═╝░╚═════╝░╚══════╝╚═╝░░╚═╝░░░╚═╝░░░░╚════╝░╚═╝░░╚═╝"
    echo -e "${NC}"
    echo -e "${CYAN}==============================================================${NC}"
    echo -e "${CYAN}CK-X Simulator: Kubernetes Certification Exam Simulator${NC}"
    echo -e "${CYAN}Practice in a realistic environment for CKA, CKAD, and more${NC}"
    echo -e "${CYAN}==============================================================${NC}"
    echo -e "${CYAN} Facing any issues? Please report at: https://github.com/hershellayton95/CK-X/issues${NC}"
    echo
}

# Function to check if a command exists
command_exists() {
    command -v "$1" >/dev/null 2>&1
}

# Function to check if Docker is running
check_docker_running() {
    
    if ! docker info >/dev/null 2>&1; then
        echo -e "${RED}✗ Docker is not running${NC}"
        echo -e "${YELLOW}Please start Docker and try again:${NC}"
        echo -e "${CYAN}1. Open Docker Desktop${NC}"
        echo -e "${CYAN}2. Wait for Docker to start${NC}"
        echo -e "${CYAN}3. Run this script again${NC}"
        exit 1
    fi
    echo
}

# Function to check system requirements
check_requirements() {
    echo -e "${BLUE}Checking System Requirements${NC}"
    echo -e "${CYAN}==============================================================${NC}"
    
    # Check Docker
    if ! command_exists docker; then
        echo -e "${RED}✗ Docker is not installed${NC}"
        echo -e "${YELLOW}Please install Docker first:${NC}"
        echo -e "${CYAN}Visit https://docs.docker.com/get-docker/ for installation instructions${NC}"
        exit 1
    fi
    echo -e "${GREEN}✓ Docker is installed${NC}"
    
    # Check if Docker is running
    check_docker_running
    
    # Check Docker Compose
    if ! command_exists docker compose; then
        echo -e "${RED}✗ Docker Compose is not installed${NC}"
        echo -e "${YELLOW}Please install Docker Compose:${NC}"
        echo -e "${CYAN}Visit https://docs.docker.com/compose/install/ for installation instructions${NC}"
        exit 1
    fi
    echo -e "${GREEN}✓ Docker Compose is installed${NC}"
    
    # Check curl (offline installs use only local bundle files)
    if [ "$SELECTED_OFFLINE" != "true" ]; then
        if ! command_exists curl; then
            echo -e "${RED}✗ curl is not installed${NC}"
            echo -e "${YELLOW}Please install curl first${NC}"
            exit 1
        fi
        echo -e "${GREEN}✓ curl is installed${NC}"
    fi
    
    echo -e "${GREEN}✓ All system requirements satisfied${NC}"
    echo
}

# Function to check if ports are available
check_ports() {
    local port=30080
    
    echo -e "${BLUE}Checking Port Availability${NC}"
    echo -e "${CYAN}==============================================================${NC}"
    
    # Try different methods to check port availability
    if command_exists ss; then
        # Using ss (modern alternative to netstat)
        if ss -tuln | grep -q ":${port} "; then
            echo -e "${RED}✗ Port ${port} is already in use${NC}"
            echo -e "${YELLOW}Please free this port and try again${NC}"
            exit 1
        fi
    elif command_exists lsof; then
        # Using lsof
        if lsof -i :${port} >/dev/null 2>&1; then
            echo -e "${RED}✗ Port ${port} is already in use${NC}"
            echo -e "${YELLOW}Please free this port and try again${NC}"
            exit 1
        fi
    else
        # Fallback: try to bind to the port
        if timeout 1 bash -c ">/dev/tcp/localhost/${port}" 2>/dev/null; then
            echo -e "${RED}✗ Port ${port} is already in use${NC}"
            echo -e "${YELLOW}Please free this port and try again${NC}"
            exit 1
        fi
    fi
    
    echo -e "${GREEN}✓ Port ${port} is available${NC}"
    echo
}

# Run Docker Compose against the installed project files.
run_compose() {
    if [ "$SELECTED_OFFLINE" = "true" ]; then
        docker compose -f docker-compose.yml -f docker-compose.offline.yml "$@"
    else
        docker compose "$@"
    fi
}

# Function to wait for service health (modified to be silent)
wait_for_service() {
    local service=$1
    local max_attempts=30
    local attempt=1
    
    # No output headers here anymore
    
    while [ $attempt -le $max_attempts ]; do
        if run_compose ps "$service" | grep -q "healthy"; then
            return 0
        fi
        # No progress dots
        sleep 2
        attempt=$((attempt + 1))
    done
    
    echo -e "${RED}✗ Timeout waiting for $service to be ready${NC}"
    return 1
}

# Function to open browser
open_browser() {
    local url="http://localhost:30080/"
    echo -e "${BLUE}Opening Browser${NC}"
    echo -e "${CYAN}==============================================================${NC}"
    
    # Try different methods to open browser
    if command_exists xdg-open; then
        # Linux with desktop environment
        xdg-open $url 2>/dev/null && echo -e "${GREEN}✓ Browser opened successfully${NC}" && return 0
    elif command_exists open; then
        # macOS
        open $url 2>/dev/null && echo -e "${GREEN}✓ Browser opened successfully${NC}" && return 0
    elif command_exists python3; then
        # Try Python as fallback
        python3 -m webbrowser $url 2>/dev/null && echo -e "${GREEN}✓ Browser opened successfully${NC}" && return 0
    elif command_exists python; then
        # Try Python 2 as last resort
        python -m webbrowser $url 2>/dev/null && echo -e "${GREEN}✓ Browser opened successfully${NC}" && return 0
    fi
    
    echo -e "${YELLOW}Could not automatically open browser. Please visit:${NC}"
    echo -e "${GREEN}http://localhost:30080/${NC}"
    return 1
}

# Main installation process
main() {
    parse_args "$@"
    if [ "$SELECTED_OFFLINE" = "true" ]; then
        verify_offline_bundle
        local bundle_version bundle_registry
        bundle_version=$(manifest_field ckxVersion)
        bundle_registry=$(manifest_field registry)
        if [ -z "$bundle_version" ]; then
            echo -e "${RED}✗ Offline bundle manifest is missing ckxVersion${NC}" >&2
            exit 1
        fi
        if [ -z "$bundle_registry" ]; then
            echo -e "${RED}✗ Offline bundle manifest is missing registry${NC}" >&2
            exit 1
        fi
        validate_version "$bundle_version" || exit 1
        if [ "$EXPLICIT_VERSION" = "1" ] && [ "$SELECTED_VERSION" != "$bundle_version" ]; then
            echo -e "${RED}✗ Offline bundle contains CK-X version ${bundle_version}, not ${SELECTED_VERSION}${NC}" >&2
            exit 1
        fi
        SELECTED_VERSION="$bundle_version"
        SELECTED_REGISTRY="$bundle_registry"
        echo -e "${GREEN}✓ Offline mode: bundle ${OFFLINE_BUNDLE_DIR} (CK-X ${SELECTED_VERSION})${NC}"
    fi
    apply_proxy_env
    print_header
    
    # Check requirements
    check_requirements
    
    # Check port
    check_ports
    
    # Create project directory
    echo -e "${BLUE}Setting Up Installation${NC}"
    echo -e "${CYAN}==============================================================${NC}"
    choose_version

    echo -e "${YELLOW}Creating project directory...${NC}"
    mkdir -p ck-x-simulator && cd ck-x-simulator
    
    if [ "$SELECTED_OFFLINE" = "true" ]; then
        echo -e "${YELLOW}Copying offline Docker Compose files...${NC}"
        cp "$OFFLINE_BUNDLE_DIR/compose/docker-compose.yaml" docker-compose.yml
        cp "$OFFLINE_BUNDLE_DIR/compose/docker-compose.offline.yaml" docker-compose.offline.yml
        if [ ! -f docker-compose.yml ] || [ ! -f docker-compose.offline.yml ]; then
            echo -e "${RED}✗ Failed to copy offline Docker Compose files${NC}"
            exit 1
        fi
        echo -e "${GREEN}✓ Offline Docker Compose files copied${NC}"
    else
        # Download docker-compose.yml
        echo -e "${YELLOW}Downloading Docker Compose file...${NC}"
        curl -fsSL https://raw.githubusercontent.com/hershellayton95/CK-X/master/docker-compose.yaml -o docker-compose.yml

        if [ ! -f docker-compose.yml ]; then
            echo -e "${RED}✗ Failed to download docker-compose.yml${NC}"
            exit 1
        fi
        echo -e "${GREEN}✓ Docker Compose file downloaded${NC}"
    fi

    write_env_file "$SELECTED_VERSION"
    echo -e "${GREEN}✓ Selected image version recorded in .env: ${SELECTED_VERSION}${NC}"
    
    if [ "$SELECTED_OFFLINE" = "true" ]; then
        # Load the host-side images only. Cluster, jumphost and workload images
        # are loaded inside their containers from the mounted read-only bundle.
        echo -e "${YELLOW}Loading host images from offline bundle...${NC}"
        if ! docker load -i "$OFFLINE_BUNDLE_DIR/images/host-images.tar" >/dev/null; then
            echo -e "${RED}✗ Failed to load host images from offline bundle${NC}" >&2
            echo -e "${YELLOW}Verify the bundle checksums with scripts/offline-bundle.sh verify.${NC}" >&2
            exit 1
        fi
        echo -e "${GREEN}✓ Host images loaded${NC}"

        # Start services
        echo -e "${YELLOW}Starting CK-X services offline (no build, no pull)...${NC}"
        if ! run_compose up -d --remove-orphans --no-build --pull never; then
            echo -e "${RED}✗ Failed to start CK-X services${NC}" >&2
            exit 1
        fi
        echo -e "${GREEN}✓ Services started${NC}"
    else
        # Pull images
        echo -e "${YELLOW}Pulling Docker images (${SELECTED_VERSION})...${NC}"
        if ! docker compose pull; then
            echo -e "${RED}✗ Failed to pull Docker images${NC}" >&2
            echo -e "${YELLOW}If this host only reaches the internet through a proxy, configure the Docker daemon proxy too (docs/guides/proxy.md), then rerun.${NC}" >&2
            exit 1
        fi
        echo -e "${GREEN}✓ Docker images pulled successfully${NC}"

        # Start services
        echo -e "${YELLOW}Starting CK-X services...${NC}"
        docker compose up -d
        echo -e "${GREEN}✓ Services started${NC}"
    fi
    
    # Combined waiting message instead of individual service wait messages
    echo -e "${YELLOW}Waiting for services to initialize...${NC}"
    wait_for_service "webapp" || exit 1
    wait_for_service "facilitator" || exit 1
    echo -e "${GREEN}✓ All services initialized successfully${NC}"
    
    echo -e "\n${BLUE}Installation Complete!${NC}"
    echo -e "${CYAN}==============================================================${NC}"
    echo -e "${GREEN}✓ CK-X Simulator has been installed successfully${NC}"
    
    # Wait a bit for the service to be fully ready
    sleep 5
    
    # Try to open browser
    open_browser
    
    echo -e "\n${BLUE}Useful Commands${NC}"
    echo -e "${CYAN}==============================================================${NC}"
    echo -e "${YELLOW}CK-X Simulator has been installed in:${NC} ${GREEN}$(pwd)${NC}, run all below commands from this directory"
    if [ "$SELECTED_OFFLINE" = "true" ]; then
        echo -e "${YELLOW}Image version:${NC} ${GREEN}${SELECTED_VERSION}${NC} (bundled offline; update by exporting and installing a new bundle)"
        echo -e "${YELLOW}Offline bundle:${NC} ${GREEN}${OFFLINE_BUNDLE_DIR}${NC} (keep this directory in place while CK-X runs)"
        echo -e "${YELLOW}Mode:${NC} ${GREEN}offline${NC} (CKX_OFFLINE=true and COMPOSE_FILE are in .env; no build or pull is performed)"
    else
        echo -e "${YELLOW}Image version:${NC} ${GREEN}${SELECTED_VERSION}${NC} (change SESSION_IMAGE_TAG in .env, then docker compose pull && docker compose up -d)"
        if [ -n "$SELECTED_HTTP_PROXY$SELECTED_HTTPS_PROXY" ]; then
            echo -e "${YELLOW}Proxy:${NC} ${GREEN}configured${NC} (HTTP(S)_PROXY and CKX_NO_PROXY are in .env)"
        fi
    fi
    echo -e "${YELLOW}To stop CK-X  ${GREEN}docker compose down --volumes --remove-orphans --rmi all${NC}"
    echo -e "${YELLOW}To Restart CK-X:${NC} ${GREEN}docker compose restart${NC}"
    echo -e "${YELLOW}To clean up all containers and images:${NC} ${GREEN}docker system prune -a${NC}"
    echo -e "${YELLOW}To remove only CK-X images:${NC} ${GREEN}docker compose down --rmi all${NC}"
    echo -e "${YELLOW}To access CK-X Simulator:${NC} ${GREEN}http://localhost:30080/${NC}"
    echo -e "${YELLOW}To access CK-X Simulator locally use:${NC} ${GREEN}http://localhost:30080/${NC}"
    echo
    echo -e "${CYAN}Thank you for installing CK-X Simulator!${NC}"
}

# Run main function
main "$@"