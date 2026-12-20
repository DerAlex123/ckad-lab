#!/usr/bin/env bash
# Seeds namespace ckad-m06, ensures AppRelease CRD exists, and confirms worker tier labels.
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAB_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
NS="ckad-m06"

echo "==> [Module 06] Ensuring TaskPulse container images are loaded..."
bash "$LAB_ROOT/scripts/ensure-images.sh"

echo "==> [Module 06] Ensuring AppRelease CRD (appreleases.taskpulse.io) is installed..."
if ! kubectl get crd appreleases.taskpulse.io >/dev/null 2>&1; then
  kubectl apply -f "$LAB_ROOT/cluster/apprelease-crd.yaml"
fi

echo "==> [Module 06] Ensuring worker node labels (tier=frontend, tier=backend) are present..."
if kubectl get node ckad-lab-worker >/dev/null 2>&1; then
  kubectl label node ckad-lab-worker tier=frontend --overwrite >/dev/null
fi
if kubectl get node ckad-lab-worker2 >/dev/null 2>&1; then
  kubectl label node ckad-lab-worker2 tier=backend --overwrite >/dev/null
fi

echo "==> [Module 06] Resetting namespace '$NS'..."
kubectl delete namespace "$NS" --ignore-not-found --wait=true
kubectl create namespace "$NS"

echo ""
echo "==> Module 06 environment ready in namespace '$NS'!"
echo "    Worker node labels:"
kubectl get nodes -L tier
