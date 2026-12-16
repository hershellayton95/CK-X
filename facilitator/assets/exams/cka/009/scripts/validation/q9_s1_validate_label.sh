#!/bin/bash
# Accept any node labelled workload=batch so the question works with both the
# single-environment cluster name and per-session k3d clusters.
NODES=$(kubectl get nodes -l workload=batch -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null)
if [ -z "$NODES" ]; then
  echo "no node carries workload=batch; label a worker node (kubectl get nodes, then kubectl label node <worker> workload=batch)"
  exit 1
fi
echo "node(s) with workload=batch: $(echo "$NODES" | tr '\n' ' ')"
exit 0
