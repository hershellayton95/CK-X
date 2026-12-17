#!/bin/bash
# Setup for Question 16: Node maintenance recovery
# The worker node whose name ends in -agent-1 was cordoned for maintenance and tainted.
# critical-app pods are stuck Pending; the student must restore service.
# Node names include the cluster name; resolve the worker instead of hardcoding it.
. "$(dirname "$0")/../lib/nodes.sh"
WORKER1=$(worker_node 1) || { echo "Unable to find the worker node whose name ends in -agent-1"; exit 1; }
kubectl create namespace maintenance --dry-run=client -o yaml | kubectl apply -f -

kubectl uncordon "$WORKER1" 2>/dev/null || true
kubectl taint nodes "$WORKER1" dedicated- 2>/dev/null || true

# Now apply the "maintenance" state
kubectl cordon "$WORKER1"
kubectl taint nodes "$WORKER1" dedicated=critical:NoSchedule

kubectl apply -f - <<EOF2
apiVersion: apps/v1
kind: Deployment
metadata:
  name: critical-app
  namespace: maintenance
spec:
  replicas: 3
  selector:
    matchLabels:
      app: critical-app
  template:
    metadata:
      labels:
        app: critical-app
    spec:
      nodeSelector:
        kubernetes.io/hostname: $WORKER1
      containers:
      - name: nginx
        image: nginx:1.27
        ports:
        - containerPort: 80
EOF2
exit 0
