#!/bin/sh

# ===============================================================================
#   KIND Cluster Setup Entrypoint Script
#   Purpose: Initialize Docker and create Kind cluster
# ===============================================================================

echo "$(date '+%Y-%m-%d %H:%M:%S') | ===== INITIALIZATION STARTED ====="
echo "$(date '+%Y-%m-%d %H:%M:%S') | Executing container startup script..."

# SSH sessions do not inherit the container environment. Persist outbound
# proxy settings for login shells and for env-setup/env-cleanup, which the
# jumphost invokes over SSH. k3d node containers receive the same values from
# env-setup so k3s/containerd image pulls can use the proxy too.
single_quote() {
    printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}
proxy_file=/etc/ckx-proxy-env
: > "$proxy_file"
if [ -n "${HTTP_PROXY:-}${HTTPS_PROXY:-}${http_proxy:-}${https_proxy:-}" ]; then
    {
        printf 'export HTTP_PROXY=%s\n' "$(single_quote "${HTTP_PROXY:-${http_proxy:-}}")"
        printf 'export HTTPS_PROXY=%s\n' "$(single_quote "${HTTPS_PROXY:-${https_proxy:-}}")"
        printf 'export http_proxy=%s\n' "$(single_quote "${http_proxy:-${HTTP_PROXY:-}}")"
        printf 'export https_proxy=%s\n' "$(single_quote "${https_proxy:-${HTTPS_PROXY:-}}")"
        printf 'export NO_PROXY=%s\n' "$(single_quote "${NO_PROXY:-${no_proxy:-}}")"
        printf 'export no_proxy=%s\n' "$(single_quote "${no_proxy:-${NO_PROXY:-}}")"
    } > "$proxy_file"
fi
chmod 644 "$proxy_file"
mkdir -p /etc/profile.d
printf 'if [ -f /etc/ckx-proxy-env ]; then . /etc/ckx-proxy-env; fi\n' > /etc/profile.d/ckx-proxy.sh
chmod 644 /etc/profile.d/ckx-proxy.sh

# Offline mode settings are needed by env-setup/env-cleanup over SSH, which do
# not inherit the container environment.
offline_env_file=/etc/ckx-offline-env
if [ "${CKX_OFFLINE:-}" = "true" ]; then
    {
        printf 'export CKX_OFFLINE=%s\n' "$(single_quote "true")"
        printf 'export CKX_OFFLINE_DIR=%s\n' "$(single_quote "${CKX_OFFLINE_DIR:-/opt/ckx-offline}")"
        printf 'export CKX_OFFLINE_REGISTRY=%s\n' "$(single_quote "${CKX_OFFLINE_REGISTRY:-offline-registry:5000}")"
    } > "$offline_env_file"
else
    : > "$offline_env_file"
fi
chmod 644 "$offline_env_file"
printf 'if [ -f /etc/ckx-offline-env ]; then . /etc/ckx-offline-env; fi\n' > /etc/profile.d/ckx-offline.sh
chmod 644 /etc/profile.d/ckx-offline.sh

# Execute current entrypoint script
if [ -f /usr/local/bin/startup.sh ]; then
    sh /usr/local/bin/startup.sh &
else
    echo "$(date '+%Y-%m-%d %H:%M:%S') | [INFO] Default startup script not found at /usr/local/bin/startup.sh"
fi

# ===============================================================================
#   Docker Readiness Check
# ===============================================================================

echo "$(date '+%Y-%m-%d %H:%M:%S') | Checking Docker service status..."
DOCKER_CHECK_COUNT=0

# Wait for docker to be ready (bounded so a broken dind fails the container
# instead of leaving the session waiting forever)
while ! docker ps; do   
    DOCKER_CHECK_COUNT=$((DOCKER_CHECK_COUNT+1))
    if [ "$DOCKER_CHECK_COUNT" -ge 60 ]; then
        echo "$(date '+%Y-%m-%d %H:%M:%S') | [ERROR] Docker did not start after 60 attempts"
        exit 1
    fi
    echo "$(date '+%Y-%m-%d %H:%M:%S') | [WAITING] Docker service not ready yet... (attempt $DOCKER_CHECK_COUNT)"
    sleep 5
done

echo "$(date '+%Y-%m-%d %H:%M:%S') | [SUCCESS] Docker service is ready and operational"

# Load the cluster images baked into this image (see Dockerfile). k3d then
# reuses them instead of pulling from ghcr.io / docker.io, which removes a
# 30-60s round-trip and makes session start independent of registry DNS.
if [ -d /opt/ckx-images ]; then
    echo "$(date '+%Y-%m-%d %H:%M:%S') | [INFO] Loading cached cluster images"
    for archive in /opt/ckx-images/*.tar; do
        [ -f "$archive" ] || continue
        if docker load -i "$archive" > /dev/null 2>&1; then
            echo "$(date '+%Y-%m-%d %H:%M:%S') | [SUCCESS] Loaded $(basename "$archive")"
        else
            echo "$(date '+%Y-%m-%d %H:%M:%S') | [WARN] Could not load $archive"
        fi
    done
fi

# Offline bundle: load the cluster and workload image archives mounted from
# the bundle. k3s pulls workload/system images from the local offline registry;
# the cluster images are also loaded locally so k3d never contacts the network.
if [ "${CKX_OFFLINE:-}" = "true" ]; then
    OFFLINE_IMAGES="${CKX_OFFLINE_DIR:-/opt/ckx-offline}/images"
    if [ -d "$OFFLINE_IMAGES" ]; then
        echo "$(date '+%Y-%m-%d %H:%M:%S') | [INFO] Loading offline bundle images from $OFFLINE_IMAGES"
        for name in cluster workloads; do
            archive="$OFFLINE_IMAGES/${name}-images.tar"
            [ -f "$archive" ] || continue
            if docker load -i "$archive" > /dev/null 2>&1; then
                echo "$(date '+%Y-%m-%d %H:%M:%S') | [SUCCESS] Loaded $(basename "$archive")"
            else
                echo "$(date '+%Y-%m-%d %H:%M:%S') | [ERROR] Could not load $archive"
            fi
        done
    fi
fi

#pull kindest/node image
# docker pull kindest/node:$KIND_DEFAULT_VERSION

#add user for ssh access
adduser -S -D -H -s /sbin/nologin -G sshd sshd

#start ssh service
/usr/sbin/sshd -D &

#install k3d (normally baked into the image; the download is a fallback)
if command -v k3d > /dev/null 2>&1; then
    echo "$(date '+%Y-%m-%d %H:%M:%S') | [INFO] k3d $(k3d version | head -1) already installed"
else
    echo "$(date '+%Y-%m-%d %H:%M:%S') | [INFO] Installing k3d"
    TAG="v${K3D_VERSION:-5.9.0}" bash /usr/local/bin/k3d-install.sh
fi

# Mark the container ready once sshd accepts connections, instead of always
# sleeping 10s. `docker compose up --wait` gates session provisioning on this
# healthcheck, so the old fixed sleep was pure startup latency.
READY_ATTEMPTS=0
while ! nc -z 127.0.0.1 22 2>/dev/null; do
    READY_ATTEMPTS=$((READY_ATTEMPTS+1))
    [ "$READY_ATTEMPTS" -ge 10 ] && break
    sleep 1
done
touch /ready

# Keep container running
tail -f /dev/null