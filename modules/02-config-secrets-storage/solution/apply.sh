#!/usr/bin/env bash
# Reference solution script for Module 02: Config, Secrets & Storage
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"
SOL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NS="ckad-m02"

echo "=== Applying Module 02 Reference Solution ($NS) ==="

kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f -

kubectl apply -f "$SOL_DIR/configmap.yaml"
kubectl apply -f "$SOL_DIR/secret.yaml"
kubectl apply -f "$SOL_DIR/pvc.yaml"

# Recreate Pod cleanly so immutable fields (volumes/env) apply idempotently
kubectl -n "$NS" delete pod taskpulse-api --ignore-not-found --wait=true
kubectl apply -f "$SOL_DIR/pod.yaml"

kubectl -n "$NS" wait --for=condition=Ready pod/taskpulse-api --timeout=90s

# Exercise 5: POST an initial task to confirm persistence on /data
kubectl -n "$NS" exec taskpulse-api -- python3 -c "
import urllib.request, json
req = urllib.request.Request(
    'http://127.0.0.1:8080/tasks',
    data=json.dumps({'title': 'Persist via PVC'}).encode(),
    headers={'Content-Type': 'application/json'},
    method='POST'
)
print(urllib.request.urlopen(req, timeout=5).read().decode())
"

echo "=== Module 02 Solution Applied ==="
