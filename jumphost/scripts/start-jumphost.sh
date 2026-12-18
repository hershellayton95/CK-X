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

service ssh start && dockerd &
tail -f /dev/null
