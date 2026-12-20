#!/usr/bin/env bash
# Prepare a clean starting state for Module 01 (Pods & kubectl Speed).
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"
MOD_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAB_ROOT="$(cd "$MOD_DIR/../.." && pwd)"
NS="ckad-m01"

echo "=== Preparing Module 01: Pods & kubectl Speed (namespace: $NS) ==="

# Ensure Module 00 images exist and are loaded into kind
bash "$LAB_ROOT/scripts/ensure-images.sh"

# Reset namespace cleanly without touching unrelated namespaces
kubectl delete namespace "$NS" --ignore-not-found --wait=true >/dev/null 2>&1 || true
kubectl create namespace "$NS"

# Remove previous inventory output
rm -f /tmp/m01-pods.txt

echo "  -> Namespace '$NS' is clean and ready."
echo "  -> Starter template: $MOD_DIR/starter/pod-template.yaml"
echo ""
echo "Ready! Open README.md, complete Exercises 1-3, then run ./verify.sh"
