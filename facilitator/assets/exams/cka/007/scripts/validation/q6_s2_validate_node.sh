#!/bin/bash
# Node names include the cluster name; resolve the worker instead of hardcoding it.
. "$(dirname "$0")/../lib/nodes.sh"
WORKER0=$(worker_node 0) || { echo "Unable to find the worker node whose name ends in -agent-0"; exit 1; }
N=$(kubectl get pod secret-1401 -n admin1401 -o jsonpath='{.spec.nodeSelector.kubernetes\.io/hostname}' 2>/dev/null)
if [ "$N" != "$WORKER0" ]; then
  echo "nodeSelector is '${N:-none}', expected $WORKER0"
  exit 1
fi
echo "Pod scheduled via nodeSelector $WORKER0"
exit 0
