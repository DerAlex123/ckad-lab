#!/usr/bin/env bash
# Bootstraps the 3-node kind cluster with Calico CNI, Traefik Ingress, Metrics Server, and AppRelease CRD.
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLUSTER_NAME="ckad-lab"

if kind get clusters 2>/dev/null | grep -qx "$CLUSTER_NAME"; then
  echo "==> Cluster '$CLUSTER_NAME' already exists. Switching context..."
  kubectl config use-context "kind-${CLUSTER_NAME}" >/dev/null
else
  echo "==> Creating 3-node kind cluster '$CLUSTER_NAME'..."
  kind create cluster --config "$SCRIPT_DIR/kind-config.yaml" --wait 120s
fi

echo "==> [1/4] Installing Calico CNI (enables real NetworkPolicy enforcement)..."
kubectl apply -f https://raw.githubusercontent.com/projectcalico/calico/v3.29.2/manifests/calico.yaml
echo "    Waiting for Calico nodes & kube-controllers..."
kubectl -n kube-system rollout status daemonset/calico-node --timeout=240s
kubectl -n kube-system rollout status deployment/calico-kube-controllers --timeout=180s

echo "    Waiting for all Kubernetes nodes to report Ready..."
kubectl wait --for=condition=Ready nodes --all --timeout=180s

echo "    Waiting for CoreDNS..."
kubectl -n kube-system rollout status deployment/coredns --timeout=180s

echo "==> [2/4] Installing Traefik Ingress Controller via Helm (NodePort 30080 -> host 8080)..."
helm repo add traefik https://traefik.github.io/charts >/dev/null 2>&1 || true
helm repo update traefik >/dev/null
helm upgrade --install traefik traefik/traefik \
  --namespace traefik --create-namespace \
  --set service.spec.type=NodePort \
  --set ports.web.nodePort=30080 \
  --set ports.websecure.nodePort=30443 \
  --set ingressClass.enabled=true \
  --set ingressClass.isDefaultClass=true \
  --set ingressRoute.dashboard.enabled=false \
  --wait --timeout 180s

echo "==> [3/4] Installing Metrics Server (patched for kind TLS)..."
kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/latest/download/components.yaml
kubectl -n kube-system patch deployment metrics-server --type='json' -p='[
  {"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}
]' || true
kubectl -n kube-system rollout status deployment/metrics-server --timeout=180s

echo "==> [4/4] Installing TaskPulse AppRelease CRD..."
kubectl apply -f "$SCRIPT_DIR/apprelease-crd.yaml"

echo ""
echo "==> Cluster '$CLUSTER_NAME' is bootstrapped and ready!"
echo "    Run ./cluster/check-cluster.sh to verify every subsystem."
