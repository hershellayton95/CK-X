#!/bin/bash
# Node names include the cluster name; resolve the worker instead of hardcoding it.
. "$(dirname "$0")/../lib/nodes.sh"
WORKER1=$(worker_node 1) || { echo "Unable to find the worker node whose name ends in -agent-1"; exit 1; }
# Validate the node is schedulable again
UNSCHEDULABLE=$(kubectl get node "$WORKER1" -o jsonpath='{.spec.unschedulable}' 2>/dev/null)
if [ "$UNSCHEDULABLE" == "true" ]; then
    echo "❌ Node $WORKER1 is still cordoned"
    exit 1
fi
echo "✅ Node $WORKER1 is uncordoned"
exit 0
