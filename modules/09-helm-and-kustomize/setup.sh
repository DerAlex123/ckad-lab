#!/usr/bin/env bash
# Module 09 Setup — Resets ckad-m09-helm, ckad-m09-dev, and ckad-m09-prod namespaces cleanly.
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAB_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

echo "==> [Module 09] Ensuring local TaskPulse images are built and loaded..."
bash "$LAB_ROOT/scripts/ensure-images.sh"

echo "==> [Module 09] Resetting namespaces ckad-m09-helm, ckad-m09-dev, and ckad-m09-prod..."
kubectl delete namespace ckad-m09-helm ckad-m09-dev ckad-m09-prod --ignore-not-found --wait=true >/dev/null
kubectl create namespace ckad-m09-helm >/dev/null
kubectl create namespace ckad-m09-dev >/dev/null
kubectl create namespace ckad-m09-prod >/dev/null

echo ""
echo "==> Module 09 environment ready!"
echo "    Namespaces: ckad-m09-helm, ckad-m09-dev, ckad-m09-prod"
echo "    Local Helm chart:    starter/taskpulse-chart/"
echo "    Kustomize templates: starter/kustomize/"
echo "    Read README.md and run ./verify.sh when done."
