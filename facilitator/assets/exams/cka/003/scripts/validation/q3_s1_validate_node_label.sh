#!/bin/bash
# Node names include the cluster name; resolve the worker instead of hardcoding it.
. "$(dirname "$0")/../lib/nodes.sh"
WORKER1=$(worker_node 1) || { echo "Unable to find the worker node whose name ends in -agent-1"; exit 1; }
# Validate the node is labeled disk=ssd
VALUE=$(kubectl get node "$WORKER1" -o jsonpath='{.metadata.labels.disk}' 2>/dev/null)
if [ "$VALUE" != "ssd" ]; then
    echo "❌ Node $WORKER1 is not labeled disk=ssd (found: '${VALUE:-none}')"
    exit 1
fi
echo "✅ Node $WORKER1 is labeled disk=ssd"
exit 0
