#!/usr/bin/env bash
# Module 07 Reference Solution Apply Script (idempotent)
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "==> [Module 07 Solution] Applying Services and fixes in namespace ckad-m07..."
kubectl apply -f "$SCRIPT_DIR/taskpulse-api-svc.yaml"
kubectl apply -f "$SCRIPT_DIR/taskpulse-nodeport.yaml"
kubectl apply -f "$SCRIPT_DIR/taskpulse-headless.yaml"
kubectl apply -f "$SCRIPT_DIR/fixed-broken-services.yaml"

echo "==> [Module 07 Solution] Waiting for EndpointSlices to populate..."
sleep 2

echo "==> [Module 07 Solution] Capturing cross-namespace CoreDNS & HTTP response to /tmp/m07-dns.txt..."
{
  echo "=== DNS Lookup ==="
  kubectl -n ckad-m07-client exec dns-client -- nslookup taskpulse-api-svc.ckad-m07.svc.cluster.local
  echo ""
  echo "=== HTTP Response ==="
  kubectl -n ckad-m07-client exec dns-client -- wget -T 5 -qO- http://taskpulse-api-svc.ckad-m07.svc.cluster.local/
  echo ""
} > /tmp/m07-dns.txt

echo "==> [Module 07 Solution] Applied successfully. Run ../verify.sh to verify."
