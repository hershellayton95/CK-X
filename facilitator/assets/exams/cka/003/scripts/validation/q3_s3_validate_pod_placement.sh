#!/bin/bash
# Node names include the cluster name; resolve the worker instead of hardcoding it.
. "$(dirname "$0")/../lib/nodes.sh"
WORKER1=$(worker_node 1) || { echo "Unable to find the worker node whose name ends in -agent-1"; exit 1; }
# Validate the pod is actually scheduled on the resolved worker
NODE=$(kubectl get pod nginx-pod -n node-select -o jsonpath='{.spec.nodeName}' 2>/dev/null)
if [ "$NODE" != "$WORKER1" ]; then
    echo "❌ Pod nginx-pod is not scheduled on $WORKER1 (found: '${NODE:-unscheduled}')"
    exit 1
fi
PHASE=$(kubectl get pod nginx-pod -n node-select -o jsonpath='{.status.phase}')
if [ "$PHASE" != "Running" ]; then
    echo "❌ Pod nginx-pod is not Running (phase: $PHASE)"
    exit 1
fi
echo "✅ Pod nginx-pod is Running on $WORKER1"
exit 0
