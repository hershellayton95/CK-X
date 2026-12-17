#!/bin/bash
# Node names include the cluster name; resolve the worker instead of hardcoding it.
. "$(dirname "$0")/../lib/nodes.sh"
WORKER1=$(worker_node 1) || { echo "Unable to find the worker node whose name ends in -agent-1"; exit 1; }
# Validate the dedicated=critical taint is no longer present
TAINTS=$(kubectl get node "$WORKER1" -o jsonpath='{.spec.taints[*].key}' 2>/dev/null)
if echo "$TAINTS" | grep -qw "dedicated"; then
    echo "❌ Node $WORKER1 still has the 'dedicated' taint"
    exit 1
fi
echo "✅ The dedicated=critical taint has been removed"
exit 0
