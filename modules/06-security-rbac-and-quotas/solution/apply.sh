#!/usr/bin/env bash
# Idempotently applies the complete reference solution for Module 06.
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAB_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
NS="ckad-m06"

kubectl get namespace "$NS" >/dev/null 2>&1 || kubectl create namespace "$NS"

if ! kubectl get crd appreleases.taskpulse.io >/dev/null 2>&1; then
  kubectl apply -f "$LAB_ROOT/cluster/apprelease-crd.yaml"
fi

echo "==> [Task 1] Applying LimitRange (default-limits) and ResourceQuota (ns-quota)..."
kubectl apply -f "$SCRIPT_DIR/task1-governance.yaml"

echo "==> [Task 2] Applying least-privilege RBAC (taskpulse-sa, pod-viewer, taskpulse-sa-viewer)..."
kubectl apply -f "$SCRIPT_DIR/task2-rbac.yaml"

echo "==> [Task 3] Deploying hardened taskpulse-secure on tier=backend node..."
kubectl apply -f "$SCRIPT_DIR/task3-secure-deployment.yaml"
kubectl -n "$NS" rollout status deploy/taskpulse-secure --timeout=120s

echo "==> [Task 4] Creating AppRelease custom resource taskpulse-v2..."
kubectl apply -f "$SCRIPT_DIR/task4-apprelease.yaml"

echo ""
echo "==> Module 06 solution applied cleanly. Run ../verify.sh to confirm."
