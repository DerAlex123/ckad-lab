#!/usr/bin/env bash
# Module 09 Verification — Validates Helm release lifecycle and Kustomize dev/prod overlays.
set -uo pipefail

export PATH="$HOME/.local/bin:$PATH"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAB_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$LAB_ROOT/scripts/lab-lib.sh"

NS_HELM="ckad-m09-helm"
NS_DEV="ckad-m09-dev"
NS_PROD="ckad-m09-prod"

probe_api_json() {
  local ns="$1" label_selector="$2"
  local pod
  pod=$(kubectl -n "$ns" get pods -l "$label_selector" --field-selector=status.phase=Running -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
  if [[ -z "$pod" ]]; then
    echo ""
    return 0
  fi
  kubectl -n "$ns" exec "$pod" -- python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/', timeout=3).read().decode())" 2>/dev/null || true
}

lab_header "Module 09 Verification — Helm & Kustomize"

# --- Tasks 1 & 2: Helm Release ---
helm_json=$(helm status taskpulse -n "$NS_HELM" -o json 2>/dev/null || true)
helm_status=$(echo "$helm_json" | jq -r '.info.status // ""' 2>/dev/null || true)
helm_rev=$(echo "$helm_json" | jq -r '.version // 0' 2>/dev/null || echo "0")

assert_eq "Helm: Release 'taskpulse' in '$NS_HELM' status is 'deployed'" "$helm_status" "deployed" \
  "Install and upgrade release 'taskpulse' from starter/taskpulse-chart in namespace $NS_HELM."

if [[ "${helm_rev:-0}" -ge 2 ]]; then
  pass "Helm: Release 'taskpulse' revision is >= 2 (current: $helm_rev)"
else
  fail "Helm: Release 'taskpulse' revision must be >= 2 (got: '${helm_rev:-0}')" \
    "Install v1 first (rev 1), then run 'helm upgrade' to v2 (rev >= 2)."
fi

helm_ready=$(kubectl -n "$NS_HELM" get deploy taskpulse-api -o jsonpath='{.status.readyReplicas}' 2>/dev/null || echo "0")
helm_img=$(kubectl -n "$NS_HELM" get deploy taskpulse-api -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null || true)
assert_eq "Helm: Deployment taskpulse-api has 3 ready replicas" "${helm_ready:-0}" "3" \
  "Upgrade Helm release 'taskpulse' with replicaCount=3."
assert_eq "Helm: Deployment taskpulse-api uses image 'taskpulse-api:2.0'" "$helm_img" "taskpulse-api:2.0" \
  "Upgrade with --set-string image.tag=2.0 (or a values file with tag: \"2.0\")."

helm_resp=$(probe_api_json "$NS_HELM" "app.kubernetes.io/instance=taskpulse")
assert_contains "Helm: Live API reports version 2.0" "$helm_resp" '"version": "2.0"' \
  "Ensure taskpulse-api pods are running taskpulse-api:2.0."
assert_contains "Helm: Live API preserves APP_ENV=helm-staging" "$helm_resp" '"environment": "helm-staging"' \
  "Preserve config.appEnv=helm-staging on upgrade (use --reuse-values or pass -f values.yaml)."

# --- Task 3a: Kustomize Dev Overlay ---
dev_ready=$(kubectl -n "$NS_DEV" get deploy dev-taskpulse-api -o jsonpath='{.status.readyReplicas}' 2>/dev/null || echo "0")
dev_img=$(kubectl -n "$NS_DEV" get deploy dev-taskpulse-api -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null || true)
assert_eq "Kustomize dev: Deployment dev-taskpulse-api in '$NS_DEV' has 1 ready replica" "${dev_ready:-0}" "1" \
  "Apply overlays/dev with namespace: ckad-m09-dev, namePrefix: dev-, and 1 replica."
assert_eq "Kustomize dev: Deployment dev-taskpulse-api uses image 'taskpulse-api:1.0'" "$dev_img" "taskpulse-api:1.0" \
  "Ensure overlays/dev keeps image taskpulse-api:1.0."

dev_resp=$(probe_api_json "$NS_DEV" "app=taskpulse-api")
assert_contains "Kustomize dev: Live API reports version 1.0" "$dev_resp" '"version": "1.0"' \
  "Check dev-taskpulse-api pod image tag."
assert_contains "Kustomize dev: Live API reports APP_ENV=dev" "$dev_resp" '"environment": "dev"' \
  "Set APP_ENV=dev in overlays/dev via configMapGenerator (behavior: merge) or a patch."

# --- Task 3b: Kustomize Prod Overlay ---
prod_ready=$(kubectl -n "$NS_PROD" get deploy prod-taskpulse-api -o jsonpath='{.status.readyReplicas}' 2>/dev/null || echo "0")
prod_img=$(kubectl -n "$NS_PROD" get deploy prod-taskpulse-api -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null || true)
assert_eq "Kustomize prod: Deployment prod-taskpulse-api in '$NS_PROD' has 3 ready replicas" "${prod_ready:-0}" "3" \
  "Apply overlays/prod with namespace: ckad-m09-prod, namePrefix: prod-, and 3 replicas (target base name taskpulse-api)."
assert_eq "Kustomize prod: Deployment prod-taskpulse-api uses image 'taskpulse-api:2.0'" "$prod_img" "taskpulse-api:2.0" \
  "Set images: [{ name: taskpulse-api, newTag: \"2.0\" }] in overlays/prod."

prod_resp=$(probe_api_json "$NS_PROD" "app=taskpulse-api")
assert_contains "Kustomize prod: Live API reports version 2.0" "$prod_resp" '"version": "2.0"' \
  "Check prod-taskpulse-api pod image tag."
assert_contains "Kustomize prod: Live API reports APP_ENV=prod" "$prod_resp" '"environment": "prod"' \
  "Set APP_ENV=prod in overlays/prod via configMapGenerator (behavior: merge) or a patch."

lab_summary
