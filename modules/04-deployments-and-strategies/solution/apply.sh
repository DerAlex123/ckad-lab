#!/usr/bin/env bash
# Idempotently applies the complete reference solution for Module 04.
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MOD_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
NS="ckad-m04"

kubectl get namespace "$NS" >/dev/null 2>&1 || kubectl create namespace "$NS"

# Ensure Blue baseline exists so Service patching is always idempotent
if ! kubectl -n "$NS" get svc taskpulse-bg-svc >/dev/null 2>&1; then
  kubectl apply -f "$MOD_DIR/starter/blue-baseline.yaml"
fi

echo "==> [Task 1] Deploying taskpulse-api v1.0 then rolling forward to v2.0..."
cur_rev="$(kubectl -n "$NS" get deploy taskpulse-api -o jsonpath='{.metadata.annotations.deployment\.kubernetes\.io/revision}' 2>/dev/null || echo "0")"
if [[ -z "$cur_rev" || ! "$cur_rev" =~ ^[0-9]+$ || "$cur_rev" -lt 2 ]]; then
  kubectl apply -f "$SCRIPT_DIR/task1-deployment-v1.yaml"
  kubectl -n "$NS" rollout status deploy/taskpulse-api --timeout=120s
fi
kubectl apply -f "$SCRIPT_DIR/task1-deployment-v2.yaml"
kubectl -n "$NS" rollout status deploy/taskpulse-api --timeout=120s

echo "==> [Task 2] Deploying taskpulse-green and switching taskpulse-bg-svc to slot=green..."
kubectl apply -f "$SCRIPT_DIR/task2-green.yaml"
kubectl -n "$NS" rollout status deploy/taskpulse-green --timeout=120s
kubectl -n "$NS" patch svc taskpulse-bg-svc \
  -p '{"spec":{"selector":{"app":"taskpulse-bg","slot":"green"}}}'

echo "==> [Task 3] Deploying 80/20 Canary (taskpulse-stable + taskpulse-canary + taskpulse-canary-svc)..."
kubectl apply -f "$SCRIPT_DIR/task3-canary.yaml"
kubectl -n "$NS" rollout status deploy/taskpulse-stable --timeout=120s
kubectl -n "$NS" rollout status deploy/taskpulse-canary --timeout=120s

echo ""
echo "==> Module 04 solution applied cleanly. Run ../verify.sh to confirm."
