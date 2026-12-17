#!/bin/bash
# Node names include the cluster name; resolve the worker instead of hardcoding it.
. "$(dirname "$0")/../lib/nodes.sh"
WORKER1=$(worker_node 1) || { echo "Unable to find the worker node whose name ends in -agent-1"; exit 1; }
if ! kubectl get pod prod-redis -n default >/dev/null 2>&1; then
  echo "Pod prod-redis not found"; exit 1
fi
TOL=$(kubectl get pod prod-redis -n default -o jsonpath='{range .spec.tolerations[*]}{.key}={.value}:{.effect}{"\n"}{end}')
SEL=$(kubectl get pod prod-redis -n default -o jsonpath='{.spec.nodeSelector.kubernetes\.io/hostname}')
NODE=$(kubectl get pod prod-redis -n default -o jsonpath='{.spec.nodeName}')
echo "$TOL" | grep -q "env_type=production:NoSchedule" || { echo "Missing toleration (have: $(echo $TOL))"; exit 1; }
[ "$SEL" = "$WORKER1" ] || { echo "nodeSelector is '${SEL:-none}', expected $WORKER1"; exit 1; }
[ "$NODE" = "$WORKER1" ] || { echo "prod-redis runs on '${NODE:-none}', expected $WORKER1"; exit 1; }
echo "prod-redis has the toleration and runs on $WORKER1"; exit 0
