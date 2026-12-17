#!/bin/bash
set -e

# Node names include the cluster name; resolve the worker instead of hardcoding it.
. "$(dirname "$0")/../lib/nodes.sh"
WORKER0=$(worker_node 0)

# Create namespace
kubectl create namespace manual-storage --dry-run=client -o yaml | kubectl apply -f -

# Create the directory on the node (this assumes we have access to the node)
mkdir -p /mnt/data

# Label the node for identification
kubectl label node "$WORKER0" kubernetes.io/hostname="$WORKER0" --overwrite

echo "Setup completed for Question 3" 