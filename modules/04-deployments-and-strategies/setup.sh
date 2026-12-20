#!/usr/bin/env bash
# Seeds namespace ckad-m04 with the Blue baseline environment for Module 04.
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAB_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
NS="ckad-m04"

echo "==> [Module 04] Ensuring TaskPulse container images are loaded..."
bash "$LAB_ROOT/scripts/ensure-images.sh"

echo "==> [Module 04] Resetting namespace '$NS'..."
kubectl delete namespace "$NS" --ignore-not-found --wait=true
kubectl create namespace "$NS"

echo "==> [Module 04] Seeding Blue/Green baseline (taskpulse-blue + taskpulse-bg-svc)..."
kubectl apply -f "$SCRIPT_DIR/starter/blue-baseline.yaml"

echo "==> [Module 04] Waiting for taskpulse-blue rollout..."
kubectl -n "$NS" rollout status deployment/taskpulse-blue --timeout=120s

echo ""
echo "==> Module 04 environment ready in namespace '$NS'!"
echo "    Run: kubectl -n $NS get deploy,pods,svc --show-labels"
