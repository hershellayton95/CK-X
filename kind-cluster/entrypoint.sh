#!/bin/sh

# ===============================================================================
#   KIND Cluster Setup Entrypoint Script
#   Purpose: Initialize Docker and create Kind cluster
# ===============================================================================

echo "$(date '+%Y-%m-%d %H:%M:%S') | ===== INITIALIZATION STARTED ====="
echo "$(date '+%Y-%m-%d %H:%M:%S') | Executing container startup script..."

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