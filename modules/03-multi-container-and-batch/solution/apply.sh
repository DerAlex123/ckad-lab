#!/usr/bin/env bash
# Reference solution script for Module 03: Multi-Container Pods & Batch Workloads
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"
SOL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NS="ckad-m03"

echo "=== Applying Module 03 Reference Solution ($NS) ==="

kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f -

# Recreate immutable resources (Pod and Job) cleanly for idempotency
kubectl -n "$NS" delete pod taskpulse-stack --ignore-not-found --wait=true
kubectl -n "$NS" delete job taskpulse-batch --ignore-not-found --wait=true

kubectl apply -f "$SOL_DIR/pod-stack.yaml"
kubectl apply -f "$SOL_DIR/daemonset.yaml"
kubectl apply -f "$SOL_DIR/job.yaml"
kubectl apply -f "$SOL_DIR/cronjob.yaml"

# Wait for Pod, DaemonSet, and Job to become ready/complete
kubectl -n "$NS" wait --for=condition=Ready pod/taskpulse-stack --timeout=90s
kubectl -n "$NS" rollout status daemonset/node-monitor --timeout=90s
kubectl -n "$NS" wait --for=condition=Complete job/taskpulse-batch --timeout=90s

echo "=== Module 03 Solution Applied ==="
