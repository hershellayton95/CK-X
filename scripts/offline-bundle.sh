#!/usr/bin/env bash
# Build, verify, and import an offline CK-X bundle.
#
# Usage:
#   scripts/offline-bundle.sh export --output <dir> [--version <tag>]
#                                    [--registry <prefix>] [--charts-dir <dir>]
#                                    [--docs-dir <dir>] [--skip-pull]
#   scripts/offline-bundle.sh import --bundle <dir> [--set host|cluster|jumphost|workloads]... [--all]
#   scripts/offline-bundle.sh verify --bundle <dir>
#
# An offline bundle contains the CK-X host images, cluster images, jumphost and
# workload images, pre-populated registry storage, cached Helm charts and
# repository indexes, cached Kubernetes manifests, a static Kubernetes docs
# snapshot, offline Helm wrapper, legacy docker-compose binary, and compose files.
# Build it on an internet-connected Linux/amd64 host, copy the directory to the
# air-gapped host, then install with:
#   scripts/install.sh --offline --bundle <dir>
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
DEFAULT_REGISTRY="ghcr.io/hershellayton95"
DEFAULT_TAG="latest"
K3D_VERSION="${K3D_VERSION:-5.9.0}"
K3S_VERSIONS=(v1.31.5-k3s1 v1.30.6-k3s1)
HELM_VERSION="${HELM_VERSION:-3.18.4}"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
info() { echo -e "${BLUE}[info]${NC} $*"; }
ok() { echo -e "${GREEN}[ok]${NC} $*"; }
warn() { echo -e "${YELLOW}[warn]${NC} $*" >&2; }
die() { echo -e "${RED}[fail]${NC} $*" >&2; exit 1; }

usage() {
  sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'
}

HOST_IMAGES=()
CLUSTER_IMAGES=()
JUMPHOST_IMAGES=()
WORKLOAD_IMAGES=()
TMP_DIRS=()
DOCS_PAGE_COUNT=0

cleanup() {
  for d in "${TMP_DIRS[@]:-}"; do
    [ -n "$d" ] && rm -rf "$d" 2>/dev/null || true
  done
}
trap cleanup EXIT

prepare_image_lists() {
  local version=$1 registry=$2
  HOST_IMAGES=(
    "${registry}/ck-x-remote-desktop:${version}"
    "${registry}/ck-x-webapp:${version}"
    "${registry}/ck-x-nginx:${version}"
    "${registry}/ck-x-jumphost:${version}"
    "${registry}/ck-x-remote-terminal:${version}"
    "${registry}/ck-x-k8s-api-server:${version}"
    "${registry}/ck-x-facilitator:${version}"
    "redis:alpine"
    "tecnativa/docker-socket-proxy:0.3.0"
    "registry:2"
  )
  CLUSTER_IMAGES=(
    "ghcr.io/k3d-io/k3d-tools:${K3D_VERSION}"
    "ghcr.io/k3d-io/k3d-proxy:${K3D_VERSION}"
  )
  local v
  for v in "${K3S_VERSIONS[@]}"; do
    CLUSTER_IMAGES+=("rancher/k3s:${v}")
  done
  CLUSTER_IMAGES+=(
    "rancher/klipper-helm:v0.9.3-build20241008"
    "rancher/klipper-lb:v0.4.9"
    "rancher/local-path-provisioner:v0.0.30"
    "rancher/mirrored-coredns-coredns:1.12.0"
    "rancher/mirrored-coredns-coredns:1.11.3"
    "rancher/mirrored-library-busybox:1.36.1"
    "rancher/mirrored-library-traefik:2.11.18"
    "rancher/mirrored-library-traefik:2.11.10"
    "rancher/mirrored-metrics-server:v0.7.2"
    "rancher/mirrored-pause:3.6"
  )
  JUMPHOST_IMAGES=(
    "alpine:latest"
    "alpine:3.14"
    "nginx:alpine"
    "nginx:latest"
    "nginx:1-alpine"
    "nginx:1.24-alpine"
    "nginx:1.25-alpine"
    "nginx:1.25"
    "nginx:1.27"
    "nginx:1.28"
    "nginx:1.19"
    "nginx:1.19.0"
    "nginx:1.20"
    "nginx:1.16"
    "nginx:1.21.0"
    "busybox:latest"
    "busybox:1.36"
    "busybox:1.28"
    "busybox:1.34"
    "busybox:1.37"
    "redis:alpine"
    "redis:latest"
    "postgres:13"
    "postgres:12"
    "postgres:latest"
    "mysql:5.7"
    "mysql:latest"
    "ubuntu:latest"
    "node:14"
    "node:14-alpine"
    "python:3.9-slim"
    "golang:1.17-alpine"
    "httpd:2-alpine"
    "fluentd:latest"
    "curlimages/curl:7.78.0"
    "curlimages/curl:8.10.1"
    "curlimages/curl:latest"
    "kodekloud/webapp-color:latest"
    "kodekloud/throw-dice:latest"
    "infoblox/dnstools:latest"
    "polinux/stress:latest"
    "registry:2"
  )
  WORKLOAD_IMAGES=(
    "bitnami/kubectl:latest"
    "bitnami/nginx:latest"
    "bitnami/redis:latest"
    "bitnami/git:latest"
    "bitnami/nginx-exporter:latest"
    "bitnami/redis-exporter:latest"
    "bitnami/redis-sentinel:latest"
    "bitnami/os-shell:latest"
    "quay.io/jetstack/cert-manager-cainjector:v1.22.0"
    "quay.io/jetstack/cert-manager-controller:v1.22.0"
    "quay.io/jetstack/cert-manager-startupapicheck:v1.22.0"
    "quay.io/jetstack/cert-manager-webhook:v1.22.0"
    "ghcr.io/nginx/nginx-gateway-fabric:1.6.0"
    "ghcr.io/nginx/nginx-gateway-fabric/nginx:1.6.0"
    "gcr.io/kubernetes-e2e-test-images/resource-consumer:1.5"
    "docker.io/alpine/kubectl:1.34.1"
    "registry.k8s.io/pause:3.10"
    "mysql:9.5.0"
    "curlimages/curl:8.5.0"
    "falcosecurity/falco:latest"
  )
}

# Canonicalize an image reference into a mirror-relative repository path and tag.
# Docker Hub official images map to library/<name>, Hub user images to
# <org>/<name>, and non-Hub images keep <registry>/<path>.
image_parts() {
  local ref=$1 tag='' repo='' host='' path=''
  case "$ref" in
    *@*) ref=${ref%@*} ;;
  esac
  # Split tag from the last path component only.
  local last=${ref##*/}
  if [[ "$last" == *:* ]]; then
    tag=${last##*:}
    repo=${ref%:*}
  else
    repo=$ref
    tag="latest"
  fi
  local first=${repo%%/*}
  if [[ "$repo" != */* ]]; then
    host="docker.io"
    path="library/$repo"
  elif [[ "$first" == *.* || "$first" == *:* || "$first" == "localhost" ]]; then
    host=$first
    path=${repo#*/}
    case "$host" in
      docker.io|index.docker.io|registry-1.docker.io)
        host="docker.io"
        ;;
    esac
  else
    host="docker.io"
    path=$repo
  fi
  printf '%s\t%s\t%s\n' "$host" "$path" "$tag"
}

registry_repo_for_image() {
  local ref=$1 host path tag
  IFS=$'\t' read -r host path tag < <(image_parts "$ref")
  if [ "$host" = "docker.io" ]; then
    printf '%s\n' "$path"
  else
    printf '%s/%s\n' "$host" "$path"
  fi
}

image_tag_for() {
  local ref=$1 host path tag
  IFS=$'\t' read -r host path tag < <(image_parts "$ref")
  printf '%s\n' "$tag"
}

ensure_helm() {
  if command -v helm >/dev/null 2>&1; then
    printf '%s' "$(command -v helm)"
    return
  fi
  local tmp="$1/helm-bin"
  mkdir -p "$tmp"
  local archive="$tmp/helm.tar.gz"
  info "Downloading Helm v${HELM_VERSION} for bundle assembly" >&2
  curl -fsSL --retry 3 "https://get.helm.sh/helm-v${HELM_VERSION}-linux-amd64.tar.gz" -o "$archive"
  tar -xzf "$archive" -C "$tmp"
  printf '%s' "$tmp/linux-amd64/helm"
}

download_chart() {
  local helm_bin=$1 charts_dir=$2 dest=$3 filename=$4
  shift 4
  if [ -n "$charts_dir" ] && [ -f "$charts_dir/$filename" ]; then
    cp -f "$charts_dir/$filename" "$dest/$filename"
    return 0
  fi
  local tmp
  tmp=$(mktemp -d)
  TMP_DIRS+=("$tmp")
  local ok=0 cmd
  for cmd in "$@"; do
    # Each fallback command is a shell snippet using $TMP and $DESTDIR.
    if TMP="$tmp" DESTDIR="$dest" HELM_BIN="$helm_bin" bash -c "$cmd" >/dev/null 2>&1; then
      if [ -f "$dest/$filename" ]; then ok=1; break; fi
    fi
  done
  # Also accept a tarball fetched by command with a different name.
  if [ "$ok" = 0 ] && [ -f "$tmp/$filename" ]; then
    cp -f "$tmp/$filename" "$dest/$filename"
    ok=1
  fi
  rm -rf "$tmp"
  if [ "$ok" != 1 ]; then
    die "Failed to obtain chart $filename"
  fi
  ok "Cached chart $filename"
}

build_index() {
  local helm_bin=$1 source_dir=$2 url=$3 output=$4
  local tmp
  tmp=$(mktemp -d)
  TMP_DIRS+=("$tmp")
  cp "$source_dir"/*.tgz "$tmp"/
  "$helm_bin" repo index "$tmp" --url "$url" >/dev/null
  cp -f "$tmp/index.yaml" "$output"
  rm -rf "$tmp"
}

prepare_docs_site() {
  local docs_dir=$1 dest=$2
  mkdir -p "$dest"
  if [ -n "$docs_dir" ]; then
    [ -d "$docs_dir" ] || die "--docs-dir not found: $docs_dir"
    [ -f "$docs_dir/docs/home/index.html" ] \
      || die "--docs-dir must contain a mirrored kubernetes.io docs root (missing docs/home/index.html)"
    cp -a "$docs_dir/." "$dest/"
    ok "Copied cached Kubernetes documentation from $docs_dir"
  else
    command -v python3 >/dev/null 2>&1 \
      || die "python3 is required to mirror Kubernetes documentation (or pass --docs-dir <dir>)"
    info "Mirroring English Kubernetes documentation from kubernetes.io"
    python3 "$ROOT_DIR/scripts/offline/mirror-kubernetes-docs.py" --output "$dest"
    [ -f "$dest/docs/home/index.html" ] || die "Failed to mirror Kubernetes documentation"
    ok "Mirrored Kubernetes documentation"
  fi
  DOCS_PAGE_COUNT=$(find "$dest/docs" -type f -name '*.html' | wc -l | tr -d ' ')
  [ "$DOCS_PAGE_COUNT" -gt 0 ] || die "Documentation snapshot contains no HTML pages"
  ok "Cached ${DOCS_PAGE_COUNT} Kubernetes documentation pages"
}

export_bundle() {
  local output='' version="$DEFAULT_TAG" registry="$DEFAULT_REGISTRY" charts_dir='' docs_dir='' skip_pull=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --output|-o) [ $# -ge 2 ] || die "--output requires a directory"; output=$2; shift 2 ;;
      --output=*) output=${1#*=}; shift ;;
      --version|-v) [ $# -ge 2 ] || die "--version requires a tag"; version=$2; shift 2 ;;
      --version=*) version=${1#*=}; shift ;;
      --registry) [ $# -ge 2 ] || die "--registry requires a prefix"; registry=$2; shift 2 ;;
      --registry=*) registry=${1#*=}; shift ;;
      --charts-dir) [ $# -ge 2 ] || die "--charts-dir requires a directory"; charts_dir=$2; shift 2 ;;
      --charts-dir=*) charts_dir=${1#*=}; shift ;;
      --docs-dir) [ $# -ge 2 ] || die "--docs-dir requires a directory"; docs_dir=$2; shift 2 ;;
      --docs-dir=*) docs_dir=${1#*=}; shift ;;
      --skip-pull) skip_pull=1; shift ;;
      -h|--help) usage; exit 0 ;;
      *) die "Unknown export option: $1" ;;
    esac
  done
  [ -n "$output" ] || die "export requires --output <dir>"
  command -v docker >/dev/null 2>&1 || die "docker is required to export a bundle"
  docker info >/dev/null 2>&1 || die "Docker daemon is not reachable"
  command -v curl >/dev/null 2>&1 || die "curl is required to export a bundle"
  command -v sha256sum >/dev/null 2>&1 || die "sha256sum is required to export a bundle"

  local out
  out=$(mkdir -p "$output" && cd "$output" && pwd)
  if [ -n "$(find "$out" -mindepth 1 -maxdepth 1 -print -quit)" ]; then
    die "Output directory must be empty: $out"
  fi
  info "Writing offline bundle to $out"
  mkdir -p "$out"/{images,manifests,helm/charts,bin,compose,registry}
  [ -z "$docs_dir" ] || [ -d "$docs_dir" ] || die "--docs-dir not found: $docs_dir"
  local tmp_root
  tmp_root=$(mktemp -d)
  TMP_DIRS+=("$tmp_root")
  local helm_bin charts_tmp
  helm_bin=$(ensure_helm "$tmp_root")
  charts_tmp="$tmp_root/charts"
  mkdir -p "$charts_tmp"
  [ -z "$charts_dir" ] || [ -d "$charts_dir" ] || die "--charts-dir not found: $charts_dir"

  info "Caching Helm charts"
  download_chart "$helm_bin" "$charts_dir" "$out/helm/charts" "nginx-25.2.22.tgz" \
    '"$HELM_BIN" pull oci://registry-1.docker.io/bitnamicharts/nginx --version 25.2.22 -d "$DESTDIR" --untar=false' \
    'curl -fsSL --retry 3 https://charts.bitnami.com/bitnami/nginx-25.2.22.tgz -o "$DESTDIR/nginx-25.2.22.tgz"'
  download_chart "$helm_bin" "$charts_dir" "$out/helm/charts" "redis-28.3.20.tgz" \
    '"$HELM_BIN" pull oci://registry-1.docker.io/bitnamicharts/redis --version 28.3.20 -d "$DESTDIR"' \
    'curl -fsSL --retry 3 https://charts.bitnami.com/bitnami/redis-28.3.20.tgz -o "$DESTDIR/redis-28.3.20.tgz"'
  download_chart "$helm_bin" "$charts_dir" "$out/helm/charts" "cert-manager-v1.22.0.tgz" \
    'curl -fsSL --retry 3 https://charts.jetstack.io/charts/cert-manager-v1.22.0.tgz -o "$DESTDIR/cert-manager-v1.22.0.tgz"'
  download_chart "$helm_bin" "$charts_dir" "$out/helm/charts" "nginx-gateway-fabric-1.6.0.tgz" \
    '"$HELM_BIN" pull oci://ghcr.io/nginx/charts/nginx-gateway-fabric --version 1.6.0 -d "$DESTDIR"'

  mkdir -p "$charts_tmp/bitnami" "$charts_tmp/jetstack"
  cp "$out/helm/charts/nginx-25.2.22.tgz" "$out/helm/charts/redis-28.3.20.tgz" "$charts_tmp/bitnami/"
  cp "$out/helm/charts/cert-manager-v1.22.0.tgz" "$charts_tmp/jetstack/"
  build_index "$helm_bin" "$charts_tmp/bitnami" "https://charts.bitnami.com/bitnami" "$out/helm/index.yaml"
  build_index "$helm_bin" "$charts_tmp/jetstack" "https://charts.jetstack.io/charts" "$out/helm/jetstack-index.yaml"

  info "Caching Kubernetes manifests and Docker CLI manifest"
  curl -fsSL --retry 3 https://github.com/kubernetes-sigs/metrics-server/releases/latest/download/components.yaml \
    -o "$out/manifests/metrics-server-components.yaml"
  curl -fsSL --retry 3 https://github.com/kubernetes-sigs/gateway-api/releases/download/v0.8.0/standard-install.yaml \
    -o "$out/manifests/gateway-api-v0.8.0-standard-install.yaml"
  curl -fsSL --retry 3 https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.2.1/standard-install.yaml \
    -o "$out/manifests/gateway-api-v1.2.1-standard-install.yaml"
  # `docker manifest inspect` talks to the upstream registry directly and
  # cannot use a daemon mirror. Cache the manifest list with a name field so
  # the offline Docker CLI wrapper can answer it locally.
  local docker_manifest="$out/manifests/docker-nginx-1.21.0-manifest.json"
  if ! DOCKER_CLI_EXPERIMENTAL=enabled docker manifest inspect nginx:1.21.0 > "$docker_manifest" 2>/dev/null; then
    cp "$ROOT_DIR/scripts/offline/docker-nginx-1.21.0-manifest.json" "$docker_manifest"
  fi
  if ! grep -q '"name"[[:space:]]*:[[:space:]]*"nginx' "$docker_manifest"; then
    sed -i '1a\  "name": "nginx:1.21.0",' "$docker_manifest"
  fi

  info "Copying offline scripts and compose files"
  cp "$ROOT_DIR/scripts/offline/helm" "$out/bin/helm"
  chmod +x "$out/bin/helm"
  cp "$ROOT_DIR/scripts/offline/docker" "$out/bin/docker"
  chmod +x "$out/bin/docker"
  curl -fsSL --retry 3 \
    "https://github.com/docker/compose/releases/download/1.29.2/docker-compose-linux-x86_64" \
    -o "$out/bin/docker-compose-linux-x86_64"
  chmod +x "$out/bin/docker-compose-linux-x86_64"
  cp "$ROOT_DIR/docker-compose.yaml" "$out/compose/docker-compose.yaml"
  cp "$ROOT_DIR/docker-compose.offline.yaml" "$out/compose/docker-compose.offline.yaml"
  cp "$ROOT_DIR/facilitator/docker-compose.session.yaml" "$out/compose/docker-compose.session.yaml"
  cp "$ROOT_DIR/facilitator/docker-compose.session.offline.yaml" "$out/compose/docker-compose.session.offline.yaml"

  info "Preparing offline Kubernetes documentation"
  prepare_docs_site "$docs_dir" "$out/docs-site"

  prepare_image_lists "$version" "$registry"

  # Include every image referenced by the cached Kubernetes manifests. This
  # covers manifests whose upstream release/latest image tag changes over time
  # (for example metrics-server) and admission/webhook images from the Gateway
  # API standard install bundle.
  local manifest
  for manifest in "$out"/manifests/*.yaml; do
    [ -f "$manifest" ] || continue
    while IFS= read -r manifest_image; do
      [ -n "$manifest_image" ] || continue
      case "$manifest_image" in
        *'$'*|*'{'*|*'}'*) continue ;;
      esac
      WORKLOAD_IMAGES+=("$manifest_image")
    done < <(sed -n 's/^[[:space:]]*\(-[[:space:]]\{1,\}\)\{0,1\}image:[[:space:]]*"\{0,1\}\([^"#[:space:]]*\)"\{0,1\}.*/\2/p' "$manifest")
  done

  # Deduplicate the image references across sets, preserving order and
  # assigning each image to the first set that needs it.
  declare -A seen_ref=() assigned=()
  local set_name ref canonical
  local -a ordered_sets=(HOST_IMAGES CLUSTER_IMAGES WORKLOAD_IMAGES JUMPHOST_IMAGES)
  for set_name in "${ordered_sets[@]}"; do
    local -n set_ref=$set_name
    local -a filtered=()
    for ref in "${set_ref[@]}"; do
      canonical="$(image_parts "$ref")"
      if [ -n "${seen_ref[$canonical]:-}" ]; then
        continue
      fi
      seen_ref["$canonical"]=1
      filtered+=("$ref")
    done
    set_ref=("${filtered[@]}")
  done

  # Build canonical image list for registry population, and detect collisions.
  declare -A registry_paths=()
  local all_images=()
  for set_name in "${ordered_sets[@]}"; do
    local -n imgs=$set_name
    for ref in "${imgs[@]}"; do
      local repo tag path_key
      repo=$(registry_repo_for_image "$ref")
      tag=$(image_tag_for "$ref")
      path_key="${repo}:${tag}"
      if [ -n "${registry_paths[$path_key]:-}" ] && [ "${registry_paths[$path_key]}" != "$ref" ]; then
        die "Registry path collision for $path_key: ${registry_paths[$path_key]} vs $ref"
      fi
      registry_paths["$path_key"]=$ref
      all_images+=("$ref")
    done
  done

  if [ "$skip_pull" = 0 ]; then
    info "Checking ${#all_images[@]} images (pulling only missing ones)"
    local i=0 local_count=0 pulled_count=0
    for ref in "${all_images[@]}"; do
      i=$((i + 1))
      if docker image inspect "$ref" >/dev/null 2>&1; then
        local_count=$((local_count + 1))
        continue
      fi
      printf '  [%d/%d] pulling %s\n' "$i" "${#all_images[@]}" "$ref"
      docker pull "$ref" >/dev/null
      pulled_count=$((pulled_count + 1))
    done
    ok "Images ready (${local_count} local, ${pulled_count} pulled)"
  else
    info "Skipping pulls; verifying all images are present locally"
    for ref in "${all_images[@]}"; do
      docker image inspect "$ref" >/dev/null 2>&1 || die "Image not present locally: $ref"
    done
  fi

  export_image_tar() {
    local name=$1; shift
    local tar="$out/images/${name}-images.tar"
    info "Saving ${name}-images.tar (${#@} images)"
    docker save -o "$tar" "$@"
  }
  local -n host_refs=HOST_IMAGES cluster_refs=CLUSTER_IMAGES jumphost_refs=JUMPHOST_IMAGES workload_refs=WORKLOAD_IMAGES
  export_image_tar host "${host_refs[@]}"
  [ "${#cluster_refs[@]}" -eq 0 ] || export_image_tar cluster "${cluster_refs[@]}"
  [ "${#jumphost_refs[@]}" -eq 0 ] || export_image_tar jumphost "${jumphost_refs[@]}"
  [ "${#workload_refs[@]}" -eq 0 ] || export_image_tar workloads "${workload_refs[@]}"

  info "Populating read-only registry storage"
  local reg_port=${CKX_OFFLINE_EXPORT_REGISTRY_PORT:-5055}
  local reg_name="ckx-offline-export-registry-$$"
  docker rm -f "$reg_name" >/dev/null 2>&1 || true
  docker run -d --name "$reg_name" \
    --user "$(id -u):$(id -g)" \
    -p "127.0.0.1:${reg_port}:5000" \
    -v "$out/registry:/var/lib/registry" \
    -e REGISTRY_STORAGE_FILESYSTEM_ROOTDIRECTORY=/var/lib/registry \
    -e REGISTRY_HTTP_ADDR=0.0.0.0:5000 \
    registry:2 >/dev/null
  local ready=0 attempt
  for attempt in $(seq 1 60); do
    if curl -fsS "http://127.0.0.1:${reg_port}/v2/" >/dev/null 2>&1; then ready=1; break; fi
    sleep 1
  done
  if [ "$ready" != 1 ]; then
    docker logs "$reg_name" >&2 || true
    docker rm -f "$reg_name" >/dev/null 2>&1 || true
    die "Temporary offline registry did not become ready"
  fi
  local local_tag
  for ref in "${all_images[@]}"; do
    repo=$(registry_repo_for_image "$ref")
    tag=$(image_tag_for "$ref")
    local_tag="127.0.0.1:${reg_port}/${repo}:${tag}"
    docker tag "$ref" "$local_tag"
    docker push "$local_tag" >/dev/null
    docker rmi "$local_tag" >/dev/null 2>&1 || true
  done
  docker rm -f "$reg_name" >/dev/null 2>&1 || true
  ok "Registry populated with ${#all_images[@]} images"

  local created_at manifest
  created_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  local host_count=${#HOST_IMAGES[@]} cluster_count=${#CLUSTER_IMAGES[@]} jumphost_count=${#JUMPHOST_IMAGES[@]} workload_count=${#WORKLOAD_IMAGES[@]} all_count=${#all_images[@]}
  manifest=$(cat <<EOF
{
  "formatVersion": 1,
  "createdAt": "${created_at}",
  "ckxVersion": "${version}",
  "registry": "${registry}",
  "architecture": "linux/amd64",
  "imageSets": {
    "host": ${host_count},
    "cluster": ${cluster_count},
    "jumphost": ${jumphost_count},
    "workloads": ${workload_count}
  },
  "imageCount": ${all_count},
  "charts": {
    "bitnami/nginx": "25.2.22",
    "bitnami/redis": "28.3.20",
    "jetstack/cert-manager": "v1.22.0",
    "oci://ghcr.io/nginx/charts/nginx-gateway-fabric": "1.6.0"
  },
  "manifests": [
    "metrics-server-components.yaml",
    "gateway-api-v0.8.0-standard-install.yaml",
    "gateway-api-v1.2.1-standard-install.yaml",
    "docker-nginx-1.21.0-manifest.json"
  ],
  "docs": {
    "source": "https://kubernetes.io/docs/",
    "entry": "docs-site/docs/home/index.html",
    "url": "/docs-site/docs/home/",
    "pages": ${DOCS_PAGE_COUNT}
  }
}
EOF
)
  printf '%s\n' "$manifest" > "$out/manifest.json"

  (cd "$out" && find . -type f ! -name SHA256SUMS -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS)
  ok "Offline bundle written to $out"
  info "Copy the directory to the offline host and run:"
  echo "  scripts/install.sh --offline --bundle <path-to-bundle>"
}

verify_bundle() {
  local bundle=$1
  [ -d "$bundle" ] || die "Bundle directory not found: $bundle"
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
    [ -e "$bundle/$rel" ] || die "Bundle is missing required path: $rel"
  done
  [ -s "$bundle/docs-site/docs/home/index.html" ] \
    || die "Documentation snapshot entry page is empty: docs-site/docs/home/index.html"
  for rel in bin/helm bin/docker bin/docker-compose-linux-x86_64; do
    [ -x "$bundle/$rel" ] || die "Bundle binary is not executable: $rel"
  done
  if [ -f "$bundle/SHA256SUMS" ]; then
    info "Verifying bundle checksums"
    (cd "$bundle" && sha256sum -c SHA256SUMS >/dev/null) || die "Bundle checksum verification failed"
  fi
  ok "Bundle verified: $bundle"
}

load_image_tar() {
  local bundle=$1 name=$2
  local tar="$bundle/images/${name}-images.tar"
  if [ ! -f "$tar" ]; then
    die "Missing image archive: $tar"
  fi
  info "Loading ${name} images from $(basename "$tar")"
  docker load -i "$tar" >/dev/null
}

import_bundle() {
  local bundle='' sets=() all=0 skip_verify=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --bundle|-b) [ $# -ge 2 ] || die "--bundle requires a directory"; bundle=$2; shift 2 ;;
      --bundle=*) bundle=${1#*=}; shift ;;
      --set) [ $# -ge 2 ] || die "--set requires host, cluster, jumphost, or workloads"; sets+=("$2"); shift 2 ;;
      --set=*) sets+=("${1#*=}"); shift ;;
      --all) all=1; shift ;;
      --skip-verify) skip_verify=1; shift ;;
      -h|--help) usage; exit 0 ;;
      *) die "Unknown import option: $1" ;;
    esac
  done
  [ -n "$bundle" ] || die "import requires --bundle <dir>"
  command -v docker >/dev/null 2>&1 || die "docker is required to import a bundle"
  docker info >/dev/null 2>&1 || die "Docker daemon is not reachable"
  bundle=$(cd "$bundle" && pwd)
  [ "$skip_verify" = 1 ] || verify_bundle "$bundle"
  if [ "$all" = 1 ]; then
    sets=(host cluster jumphost workloads)
  elif [ "${#sets[@]}" -eq 0 ]; then
    sets=(host)
  fi
  local set
  for set in "${sets[@]}"; do
    case "$set" in
      host|cluster|jumphost|workloads) load_image_tar "$bundle" "$set" ;;
      *) die "Unknown image set: $set" ;;
    esac
  done
  ok "Imported offline images: ${sets[*]}"
}

cmd=${1:-}
[ -n "$cmd" ] || { usage >&2; exit 2; }
shift
case "$cmd" in
  export) export_bundle "$@" ;;
  import) import_bundle "$@" ;;
  verify)
    bundle=''
    while [ $# -gt 0 ]; do
      case "$1" in
        --bundle|-b) bundle=${2:-}; shift 2 ;;
        --bundle=*) bundle=${1#*=}; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "Unknown verify option: $1" ;;
      esac
    done
    [ -n "$bundle" ] || die "verify requires --bundle <dir>"
    verify_bundle "$bundle"
    ;;
  -h|--help|help) usage ;;
  *) die "Unknown command: $cmd" ;;
esac
