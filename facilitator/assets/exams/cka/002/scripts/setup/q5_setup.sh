#!/bin/bash
set -e

# Node names include the cluster name; resolve the worker instead of hardcoding it.
. "$(dirname "$0")/../lib/nodes.sh"
WORKER1=$(worker_node 1)

# Create namespace
kubectl create namespace scheduling --dry-run=client -o yaml | kubectl apply -f -

# Ensure the target node exists and is labeled with hostname
kubectl label node "$WORKER1" kubernetes.io/hostname="$WORKER1" --overwrite

echo "Setup completed for Question 5" 