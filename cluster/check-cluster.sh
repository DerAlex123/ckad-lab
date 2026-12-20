#!/usr/bin/env bash
# Health check verifying all CKAD lab cluster subsystems.
set -uo pipefail
export PATH="$HOME/.local/bin:$PATH"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../scripts/lab-lib.sh"

lab_header "CKAD Lab Cluster Health Check"

# 1. Context & Nodes
ctx="$(kubectl config current-context 2>/dev/null || true)"
assert_eq "Active kubectl context is kind-ckad-lab" "$ctx" "kind-ckad-lab" "Run: kubectl config use-context kind-ckad-lab"

ready_nodes="$(kubectl get nodes --no-headers 2>/dev/null | awk '$2=="Ready"' | wc -l | tr -d ' ')"
assert_eq "All 3 nodes are Ready" "$ready_nodes" "3" "Check: kubectl get nodes"

# 2. Calico CNI
calico_ready="$(kubectl -n kube-system get ds calico-node -o jsonpath='{.status.numberReady}' 2>/dev/null || echo 0)"
assert_eq "Calico CNI DaemonSet has 3 ready pods" "$calico_ready" "3" "Check: kubectl -n kube-system get pods -l k8s-app=calico-node"

# 3. CoreDNS
coredns_ready="$(kubectl -n kube-system get deploy coredns -o jsonpath='{.status.readyReplicas}' 2>/dev/null || echo 0)"
assert_cmd "CoreDNS deployment has ready replicas (got: ${coredns_ready:-0})" "[[ ${coredns_ready:-0} -ge 1 ]]" "Check: kubectl -n kube-system get pods -l k8s-app=kube-dns"

# 4. Traefik Ingress
traefik_ready="$(kubectl -n traefik get deploy traefik -o jsonpath='{.status.readyReplicas}' 2>/dev/null || echo 0)"
assert_eq "Traefik Ingress Controller is ready" "$traefik_ready" "1" "Check: kubectl -n traefik get pods"

ingress_class="$(kubectl get ingressclass traefik -o jsonpath='{.metadata.name}' 2>/dev/null || true)"
assert_eq "IngressClass 'traefik' exists" "$ingress_class" "traefik" "Check: kubectl get ingressclass"

http_code="$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/ 2>/dev/null || echo 000)"
assert_eq "Traefik responds on localhost:8080 (404 expected with no routes)" "$http_code" "404" "Check port mapping 8080->30080 in kind-config.yaml"

# 5. Metrics Server
assert_cmd "Metrics Server responds to 'kubectl top nodes'" "kubectl top nodes" "Metrics Server may need ~20s after boot; re-run in a few seconds."

# 6. Sample CRD
crd_name="$(kubectl get crd appreleases.taskpulse.io -o jsonpath='{.metadata.name}' 2>/dev/null || true)"
assert_eq "Sample CRD 'appreleases.taskpulse.io' is registered" "$crd_name" "appreleases.taskpulse.io" "Apply cluster/apprelease-crd.yaml"

lab_summary
