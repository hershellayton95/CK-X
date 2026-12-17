#!/bin/bash
# The control-plane node name includes the cluster name; resolve it instead of
# hardcoding k3d-cluster-server-0 or k3d-ckx-<id>-server-0.
. "$(dirname "$0")/../lib/nodes.sh"
CP=$(control_plane_node) || { echo "Control-plane node not found"; exit 1; }
NS=$(kubectl get pod my-busybox -n dev2406 -o jsonpath='{.spec.nodeSelector.kubernetes\.io/hostname}' 2>/dev/null)
NODE=$(kubectl get pod my-busybox -n dev2406 -o jsonpath='{.spec.nodeName}' 2>/dev/null)
[ "$NS" = "$CP" ] || { echo "nodeSelector is '${NS:-none}', expected $CP"; exit 1; }
[ -z "$NODE" ] && { echo "Pod is not scheduled yet"; exit 1; }
[ "$NODE" = "$CP" ] || { echo "Pod runs on '$NODE', expected $CP"; exit 1; }
echo "Pod scheduled on $CP"; exit 0
