#!/bin/bash
# Setup for Question 3: Node labeling and nodeSelector
# Node names include the cluster name; resolve the worker instead of hardcoding it.
. "$(dirname "$0")/../lib/nodes.sh"
WORKER1=$(worker_node 1) || { echo "Unable to find the worker node whose name ends in -agent-1"; exit 1; }
kubectl create namespace node-select --dry-run=client -o yaml | kubectl apply -f -
# Remove any label left over from a previous run
kubectl label node "$WORKER1" disk- 2>/dev/null || true
exit 0
