#!/usr/bin/env bash
# Prepare a clean starting state for Module 03 (Multi-Container Pods & Batch Workloads).
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"
MOD_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAB_ROOT="$(cd "$MOD_DIR/../.." && pwd)"
NS="ckad-m03"

echo "=== Preparing Module 03: Multi-Container & Batch (namespace: $NS) ==="

# Ensure Module 00 images exist and are loaded into kind
bash "$LAB_ROOT/scripts/ensure-images.sh"

# Reset namespace cleanly without touching unrelated namespaces
kubectl delete namespace "$NS" --ignore-not-found --wait=true >/dev/null 2>&1 || true
kubectl create namespace "$NS"

echo "  -> Namespace '$NS' is clean and ready."
echo "  -> Starter templates in: $MOD_DIR/starter/"
echo ""
echo "Ready! Open README.md, complete Exercises 1-4, then run ./verify.sh"
