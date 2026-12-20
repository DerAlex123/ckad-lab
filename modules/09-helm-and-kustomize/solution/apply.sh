#!/usr/bin/env bash
# Module 09 Reference Solution Apply Script (idempotent)
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MOD_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
CHART_DIR="$MOD_DIR/starter/taskpulse-chart"

# Ensure target namespaces exist if apply.sh is run standalone
for ns in ckad-m09-helm ckad-m09-dev ckad-m09-prod; do
  kubectl get namespace "$ns" >/dev/null 2>&1 || kubectl create namespace "$ns" >/dev/null
done

echo "==> [Module 09 Solution] Deploying Helm release 'taskpulse' in ckad-m09-helm..."
if ! helm status taskpulse -n ckad-m09-helm >/dev/null 2>&1; then
  echo "    -> Revision 1: Installing taskpulse-api:1.0 (2 replicas, APP_ENV=helm-staging)..."
  helm install taskpulse "$CHART_DIR" \
    --namespace ckad-m09-helm \
    -f "$SCRIPT_DIR/helm-values-v1.yaml" \
    --wait --timeout 120s
fi

echo "    -> Upgrading to taskpulse-api:2.0 (3 replicas, APP_ENV=helm-staging)..."
helm upgrade --install taskpulse "$CHART_DIR" \
  --namespace ckad-m09-helm \
  -f "$SCRIPT_DIR/helm-values-v2.yaml" \
  --wait --timeout 120s

echo "==> [Module 09 Solution] Applying Kustomize dev & prod overlays..."
kubectl apply -k "$SCRIPT_DIR/kustomize/overlays/dev"
kubectl apply -k "$SCRIPT_DIR/kustomize/overlays/prod"

echo "==> [Module 09 Solution] Waiting for Kustomize Deployments to become Ready..."
kubectl -n ckad-m09-dev rollout status deployment/dev-taskpulse-api --timeout=120s
kubectl -n ckad-m09-prod rollout status deployment/prod-taskpulse-api --timeout=120s

echo "==> [Module 09 Solution] Applied successfully. Run ../verify.sh to verify."
