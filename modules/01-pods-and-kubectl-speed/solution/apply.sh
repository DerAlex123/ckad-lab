#!/usr/bin/env bash
# Reference solution script for Module 01: Pods & kubectl Speed
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"
SOL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NS="ckad-m01"

echo "=== Applying Module 01 Reference Solution ($NS) ==="

kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f -

# Recreate pods idempotently (Pod spec fields like container name/args are immutable)
kubectl -n "$NS" delete pod taskpulse-api taskpulse-check --ignore-not-found --wait=true

kubectl apply -f "$SOL_DIR/taskpulse-api-pod.yaml"
kubectl apply -f "$SOL_DIR/taskpulse-check-pod.yaml"

# Wait for taskpulse-api to be Ready
kubectl -n "$NS" wait --for=condition=Ready pod/taskpulse-api --timeout=60s

# Wait for one-shot pod taskpulse-check to reach Succeeded
for _ in $(seq 1 30); do
  phase="$(kubectl -n "$NS" get pod taskpulse-check -o jsonpath='{.status.phase}' 2>/dev/null || true)"
  if [[ "$phase" == "Succeeded" ]]; then
    break
  fi
  sleep 1
done

# Export sorted pod inventory
kubectl -n "$NS" get pods --sort-by=.metadata.name \
  -o custom-columns=NAME:.metadata.name,STATUS:.status.phase \
  > /tmp/m01-pods.txt

echo "=== Module 01 Solution Applied ==="
