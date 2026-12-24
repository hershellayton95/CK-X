#!/bin/bash
# Setup for Question 7: resource usage scripts and a metrics API.
mkdir -p /tmp/exam/7
rm -f /tmp/exam/7/node.sh /tmp/exam/7/pod.sh

if ! kubectl get deployment metrics-server -n kube-system >/dev/null 2>&1; then
  METRICS_MANIFEST="${CKX_OFFLINE_DIR:-/opt/ckx-offline}/manifests/metrics-server-components.yaml"
  if [ -f "$METRICS_MANIFEST" ]; then
    kubectl apply -f "$METRICS_MANIFEST" >/dev/null 2>&1 || true
  else
    kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/latest/download/components.yaml >/dev/null 2>&1 || true
  fi
  if kubectl get deployment metrics-server -n kube-system >/dev/null 2>&1; then
    kubectl -n kube-system patch deployment metrics-server --type=json \
      -p '[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]' >/dev/null 2>&1 || true
    kubectl -n kube-system rollout status deployment/metrics-server --timeout=120s >/dev/null 2>&1 || true
  fi
fi

echo "Setup completed for Question 7"
