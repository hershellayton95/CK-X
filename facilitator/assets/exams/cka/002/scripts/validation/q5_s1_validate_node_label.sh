#!/bin/bash
set -e

# Node names include the cluster name; resolve the worker instead of hardcoding it.
. "$(dirname "$0")/../lib/nodes.sh"
WORKER1=$(worker_node 1)

# Check if node exists
kubectl get node "$WORKER1" || {
    echo "Node $WORKER1 not found"
    exit 1
}

# Check if node has the required label
LABEL_VALUE=$(kubectl get node "$WORKER1" -o jsonpath='{.metadata.labels.disk}')
if [[ "$LABEL_VALUE" != "ssd" ]]; then
    echo "Node $WORKER1 does not have the correct label. Expected disk=ssd, got disk=$LABEL_VALUE"
    exit 1
fi

echo "Node label validation successful"
exit 0 