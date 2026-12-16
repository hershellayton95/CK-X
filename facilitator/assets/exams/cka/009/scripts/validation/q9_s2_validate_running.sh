#!/bin/bash
J=$(kubectl get pod pending-pod -n pending-lab -o json 2>/dev/null) || { echo "Pod pending-pod not found in pending-lab"; exit 1; }
PH=$(echo "$J" | jq -r '.status.phase // "unknown"')
if [ "$PH" != "Running" ]; then
  echo "pod phase is '$PH', expected Running - label an available worker node with workload=batch"
  exit 1
fi
NODE=$(echo "$J" | jq -r '.spec.nodeName // "none"')
LABEL=$(kubectl get node "$NODE" -o jsonpath='{.metadata.labels.workload}' 2>/dev/null)
if [ "$LABEL" != "batch" ]; then
  echo "pod runs on '$NODE', which does not carry workload=batch"
  exit 1
fi
echo "pending-pod Running on $NODE (workload=batch)"
exit 0
