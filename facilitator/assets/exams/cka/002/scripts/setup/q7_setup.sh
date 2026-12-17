#!/bin/bash
set -e

# Node names include the cluster name; resolve the worker instead of hardcoding it.
. "$(dirname "$0")/../lib/nodes.sh"
WORKER0=$(worker_node 0)

# Create namespace if not exists (reusing scheduling namespace from Q5)
kubectl create namespace scheduling --dry-run=client -o yaml | kubectl apply -f -

# Ensure the node exists
kubectl get node "$WORKER0" || {
  echo "Required worker node ($WORKER0) not found"
  exit 1
}

echo "Setup completed for Question 7" 