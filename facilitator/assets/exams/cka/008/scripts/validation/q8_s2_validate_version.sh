#!/bin/bash
. "$(dirname "$0")/../lib/nodes.sh"
# Fixed auxiliary node created by the Q8 setup script.
NEW=k3d-cka-node1-0
CP=$(control_plane_node) || { echo "❌ Could not find the control-plane node"; exit 1; }
NEWV=$(kubectl get node "$NEW" -o jsonpath='{.status.nodeInfo.kubeletVersion}' 2>/dev/null)
CPV=$(kubectl get node "$CP" -o jsonpath='{.status.nodeInfo.kubeletVersion}' 2>/dev/null)
if [ -z "$NEWV" ] || [ -z "$CPV" ]; then
  echo "❌ Could not read the kubelet version from $NEW or $CP"
  exit 1
fi
if [ "$NEWV" != "$CPV" ]; then
  echo "❌ Node $NEW runs $NEWV, control plane runs $CPV"
  exit 1
fi
echo "✅ Node $NEW runs $NEWV, same as the control plane"
exit 0
