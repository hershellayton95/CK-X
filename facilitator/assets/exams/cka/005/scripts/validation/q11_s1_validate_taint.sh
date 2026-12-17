#!/bin/bash
# Node names include the cluster name; resolve the worker instead of hardcoding it.
. "$(dirname "$0")/../lib/nodes.sh"
WORKER1=$(worker_node 1) || { echo "Unable to find the worker node whose name ends in -agent-1"; exit 1; }
TAINTS=$(kubectl get node "$WORKER1" -o jsonpath='{range .spec.taints[*]}{.key}={.value}:{.effect}{"\n"}{end}' 2>/dev/null)
if echo "$TAINTS" | grep -q "env_type=production:NoSchedule"; then
  echo "Taint present"; exit 0
fi
echo "Taint env_type=production:NoSchedule not found (have: $(echo $TAINTS))"; exit 1
