#!/bin/bash
# Node names include the cluster name; resolve the worker instead of hardcoding it.
. "$(dirname "$0")/../lib/nodes.sh"
WORKER1=$(worker_node 1) || { echo "Unable to find the worker node whose name ends in -agent-1"; exit 1; }
# Validate the pods are running on the resolved worker
OFF=$(kubectl get pods -n maintenance -l app=critical-app --field-selector=status.phase=Running -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' | grep -Fxv "$WORKER1" || true)
TOTAL=$(kubectl get pods -n maintenance -l app=critical-app --field-selector=status.phase=Running --no-headers 2>/dev/null | wc -l)
if [ "$TOTAL" -lt 3 ]; then
    echo "❌ Expected 3 Running pods, found $TOTAL"
    exit 1
fi
if [ "$OFF" -ne 0 ]; then
    echo "❌ Some critical-app pods are not on $WORKER1"
    kubectl get pods -n maintenance -l app=critical-app -o wide
    exit 1
fi
echo "✅ All critical-app pods run on $WORKER1"
exit 0
