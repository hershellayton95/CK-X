#!/bin/bash
# Node names include the cluster name; resolve the worker instead of hardcoding it.
. "$(dirname "$0")/../lib/nodes.sh"
WORKER1=$(worker_node 1) || { echo "Unable to find the worker node whose name ends in -agent-1"; exit 1; }
NODES=$(kubectl get pods -n drain-ex08 -l app=drain-demo -o jsonpath='{.items[*].spec.nodeName}' 2>/dev/null)
if ! echo "$NODES" | tr ' ' '\n' | grep -Fxq "$WORKER1"; then
  echo "No drain-demo pod runs on $WORKER1 (pods on: ${NODES:-none})"
  exit 1
fi
echo "drain-demo pods include $WORKER1"
exit 0
