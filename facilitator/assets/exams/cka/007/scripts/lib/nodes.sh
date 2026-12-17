#!/bin/bash
# Worker-node discovery shared by lab setup and validation scripts.
#
# k3d names nodes after the cluster: `k3d-cluster-agent-N` in single-environment
# mode and `k3d-ckx-<12 hex>-agent-N` in a multisession lab. Lab scripts must
# not hardcode either name, or the lab only works in one deployment mode.
#
# Usage from a script in scripts/setup/ or scripts/validation/:
#   . "$(dirname "$0")/../lib/nodes.sh"
#   WORKER0=$(worker_node 0) || exit 1
#   WORKER1=$(worker_node 1) || exit 1
#
# `worker_node N` prints the node whose name ends in `-agent-N`. If no node
# matches (for example a differently named upstream cluster), it falls back to
# the N-th non-server node in name order.

worker_node() {
  local index=${1:-0} name
  name=$(kubectl get nodes -o 'jsonpath={range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null \
    | grep -E -- "-agent-${index}$" | head -n 1)
  if [ -z "$name" ]; then
    name=$(kubectl get nodes -o 'jsonpath={range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null \
      | grep -vE -- '-server-[0-9]+$' | sort | sed -n "$((index + 1))p")
  fi
  if [ -z "$name" ]; then
    echo "worker_node: no worker node found for index $index" >&2
    return 1
  fi
  printf '%s\n' "$name"
}
