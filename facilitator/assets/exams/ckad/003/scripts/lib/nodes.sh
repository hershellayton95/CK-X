#!/bin/bash
# Control-plane node discovery shared by this lab's validation scripts.
#
# k3d names nodes after the cluster: `k3d-cluster-server-0` in
# single-environment mode and `k3d-ckx-<12 hex>-server-0` in a multisession
# lab. Resolve the control-plane node instead of hardcoding either name.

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
