#!/bin/bash
# Control-plane and cluster discovery for this lab.
#
# k3d names the cluster and its nodes together:
#   single-environment: cluster `cluster`, nodes `k3d-cluster-server-0` and
#     `k3d-cluster-agent-N`
#   multisession: cluster `ckx-<12 hex>`, nodes `k3d-ckx-<12 hex>-server-0`
#     and `k3d-ckx-<12 hex>-agent-N`
# Do not hardcode either mode's names; resolve them from the live cluster.

control_plane_node() {
  local name
  name=$(kubectl get nodes -o 'jsonpath={range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null \
    | grep -E -- '-server-[0-9]+$' | head -n 1)
  if [ -z "$name" ]; then
    name=$(kubectl get nodes -l node-role.kubernetes.io/control-plane \
      -o 'jsonpath={.items[0].metadata.name}' 2>/dev/null)
  fi
  if [ -z "$name" ]; then
    echo "control_plane_node: no control-plane node found" >&2
    return 1
  fi
  printf '%s\n' "$name"
}

cluster_name() {
  local context name=''
  context=$(kubectl config current-context 2>/dev/null || true)
  if [ -n "$context" ]; then
    name=${context#k3d-}
    if [ -n "$name" ] && [ "$name" != "$context" ]; then
      printf '%s\n' "$name"
      return 0
    fi
  fi
  if [ -r /etc/ckx-env ]; then
    name=$(sed -n 's/^CLUSTER_NAME=//p' /etc/ckx-env | head -n 1)
    name=${name%\"}; name=${name#\"}
    name=${name%\'}; name=${name#\'}
    if [ -n "$name" ]; then
      printf '%s\n' "$name"
      return 0
    fi
  fi
  echo "cluster_name: could not determine k3d cluster name" >&2
  return 1
}
