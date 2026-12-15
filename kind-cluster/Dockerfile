FROM docker:29.9.3-dind

# Accept build-time architecture argument
ARG TARGETARCH

#install curl
RUN apk add --no-cache curl
# use our own to start kind cluster
COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh

# persist existing entrypoint
RUN cp /usr/local/bin/dockerd-entrypoint.sh /usr/local/bin/startup.sh

#copy scripts
COPY scripts/ /usr/local/bin/

#make scripts executable
RUN chmod +x /usr/local/bin/env-setup
RUN chmod +x /usr/local/bin/env-cleanup
RUN chmod +x /usr/local/bin/k3d-install.sh

ENV KIND_DEFAULT_VERSION=v1.32.3

RUN apk add --no-cache openssh-server bash openssh-server-pam

# Cache the images k3d pulls on every cluster creation (k3s, k3d tools and the
# k3d load balancer). They are loaded by entrypoint.sh, so starting a session
# needs no registry access and skips a 30-60s network round-trip.
ARG K3D_VERSION=5.8.3
ARG K3S_VERSION=v1.31.5-k3s1
ENV K3D_VERSION=${K3D_VERSION} K3S_VERSION=${K3S_VERSION}

# Bake the k3d CLI as well. The entrypoint used to download it from GitHub on
# every session start, which took ~18s before the cluster could even be created.
RUN TAG="v${K3D_VERSION}" bash /usr/local/bin/k3d-install.sh && k3d --version

RUN apk add --no-cache skopeo && \
    mkdir -p /opt/ckx-images && \
    for img in \
      "ghcr.io/k3d-io/k3d-tools:${K3D_VERSION}" \
      "ghcr.io/k3d-io/k3d-proxy:${K3D_VERSION}" \
      "rancher/k3s:${K3S_VERSION}"; do \
      name=$(echo "$img" | tr '/:' '__'); \
      echo "Caching $img"; \
      skopeo copy --retry-times 3 --dest-compress \
        "docker://$img" "docker-archive:/opt/ckx-images/${name}.tar:$img"; \
    done && \
    ls -lh /opt/ckx-images && \
    apk del skopeo

RUN ssh-keygen -A

# allow root ssh login without password 
RUN sed -i 's/#PermitRootLogin prohibit-password/PermitRootLogin yes/' /etc/ssh/sshd_config
RUN sed -i 's/#PasswordAuthentication yes/PasswordAuthentication yes/' /etc/ssh/sshd_config
RUN sed -i 's/#PermitEmptyPasswords no/PermitEmptyPasswords yes/' /etc/ssh/sshd_config
RUN sed -i 's/#PubkeyAuthentication yes/PubkeyAuthentication no/' /etc/ssh/sshd_config
RUN sed -i 's/^#UsePAM yes/UsePAM no/' /etc/ssh/sshd_config

# create a non-login user for ssh access
RUN adduser -D -s /bin/bash candidate
RUN passwd -d candidate

# #set not password for candidate user
RUN echo "candidate::0:0:candidate:/home/candidate:/bin/bash" > /etc/passwd
RUN echo "candidate:x:1000:1000:candidate:/home/candidate:/bin/bash" >> /etc/passwd

# create a home directory for the candidate user
RUN mkdir -p /home/candidate
RUN chown -R candidate: /home/candidate

EXPOSE 6443
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]