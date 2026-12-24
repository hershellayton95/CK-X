#!/bin/bash
# Setup script for Question 10: Container resource limits

# Remove any existing container with the same name
docker rm -f limited-resources &> /dev/null

# Offline bundles include the polinux/stress image. Prefer already
# loaded/mirrored images instead of trying to install stress-ng from the
# internet.
if [ "${CKX_OFFLINE:-}" = "true" ]; then
    if ! docker image inspect stress:latest &> /dev/null; then
        if docker image inspect polinux/stress:latest &> /dev/null || docker pull polinux/stress:latest &> /dev/null; then
            docker tag polinux/stress:latest stress:latest &> /dev/null || true
        elif docker image inspect progrium/stress:latest &> /dev/null || docker pull progrium/stress:latest &> /dev/null; then
            docker tag progrium/stress:latest stress:latest &> /dev/null || true
        fi
        if ! docker image inspect stress:latest &> /dev/null; then
            echo "ERROR: stress image is missing from the offline bundle" >&2
            exit 1
        fi
    fi
else
    # Pull the stress image
    docker pull progrium/stress:latest &> /dev/null || docker pull polinux/stress:latest &> /dev/null

    # If neither of the stress images are available, create a simple stress image
    if [ $? -ne 0 ]; then
        mkdir -p /tmp/exam/q10
        cat > /tmp/exam/q10/Dockerfile << EOF
FROM alpine:latest
RUN apk add --no-cache stress-ng
ENTRYPOINT ["stress-ng"]
EOF
        docker build -t stress:latest /tmp/exam/q10
    fi
fi

echo "Setup for Question 10 complete."
exit 0 