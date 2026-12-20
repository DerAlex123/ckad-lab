#!/usr/bin/env bash
# Module 08 Reference Solution Apply Script (idempotent)
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "==> [Module 08 Solution] Applying Traefik Ingress and Calico NetworkPolicies in ckad-m08..."
kubectl apply -f "$SCRIPT_DIR/taskpulse-ingress.yaml"
kubectl apply -f "$SCRIPT_DIR/netpol-default-deny.yaml"
kubectl apply -f "$SCRIPT_DIR/netpol-allow-dns.yaml"
kubectl apply -f "$SCRIPT_DIR/netpol-allow-to-api.yaml"
kubectl apply -f "$SCRIPT_DIR/netpol-allow-frontend-egress.yaml"
kubectl apply -f "$SCRIPT_DIR/netpol-allow-ingress-to-frontend.yaml"

echo "==> [Module 08 Solution] Waiting briefly for Traefik routes and Calico dataplane sync..."
sleep 3

echo "==> [Module 08 Solution] Applied successfully. Run ../verify.sh to verify."
