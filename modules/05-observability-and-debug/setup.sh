#!/usr/bin/env bash
# Seeds namespace ckad-m05 with 4 intentionally broken Pods for Module 05 debugging exercises.
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAB_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
NS="ckad-m05"

echo "==> [Module 05] Ensuring TaskPulse container images are loaded..."
bash "$LAB_ROOT/scripts/ensure-images.sh"

echo "==> [Module 05] Resetting namespace '$NS' and stale output files..."
rm -f /tmp/m05-top.txt /tmp/m05-logs.txt
kubectl delete namespace "$NS" --ignore-not-found --wait=true
kubectl create namespace "$NS"

echo "==> [Module 05] Deploying 4 intentionally broken Pods..."
kubectl apply -f "$SCRIPT_DIR/starter/broken-workloads.yaml"

echo ""
echo "==> Module 05 environment ready in namespace '$NS'!"
echo "    Wait ~5 seconds, then inspect the broken workloads:"
echo "      kubectl -n $NS get pods"
