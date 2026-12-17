#!/bin/bash
# Node names include the cluster name; resolve the worker instead of hardcoding it.
. "$(dirname "$0")/../lib/nodes.sh"
WORKER1=$(worker_node 1) || { echo "Unable to find the worker node whose name ends in -agent-1"; exit 1; }
if ! kubectl get pod dev-redis -n default >/dev/null 2>&1; then
  echo "Pod dev-redis not found"; exit 1
fi
NODE=$(kubectl get pod dev-redis -n default -o jsonpath='{.spec.nodeName}')
if [ -z "$NODE" ]; then echo "dev-redis is not scheduled yet"; exit 1; fi
if [ "$NODE" = "$WORKER1" ]; then
  echo "dev-redis is scheduled on the tainted node $WORKER1"; exit 1
fi
echo "dev-redis exists and runs on $NODE (not the tainted node)"; exit 0
