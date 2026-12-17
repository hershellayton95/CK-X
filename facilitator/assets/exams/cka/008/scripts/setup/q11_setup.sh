#!/bin/bash
set -e
# Setup for Question 11: taint the control-plane node so the DaemonSet needs
# an explicit toleration to place a Pod there.
. "$(dirname "$0")/../lib/nodes.sh"
CP=$(control_plane_node) || {
  echo "WARNING: control-plane node not found" >&2
  exit 1
}
kubectl create namespace project-tiger --dry-run=client -o yaml | kubectl apply -f - >/dev/null

kubectl taint nodes "$CP" node-role.kubernetes.io/control-plane:NoSchedule --overwrite >/dev/null

echo "Setup completed for Question 11"
