#!/usr/bin/env bash
# Automated verification for Module 04 — Deployments & Release Strategies.
set -uo pipefail

export PATH="$HOME/.local/bin:$PATH"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAB_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=../../scripts/lab-lib.sh
source "$LAB_ROOT/scripts/lab-lib.sh"

NS="ckad-m04"

count_ready_endpoints() {
  local svc="$1"
  kubectl -n "$NS" get endpointslices -l "kubernetes.io/service-name=${svc}" -o json 2>/dev/null \
    | jq '[.items[]? | (.endpoints // [])[] | select(.conditions.ready == true)] | length' 2>/dev/null || echo "0"
}

lab_header "Module 04 Verification — Deployments & Release Strategies ($NS)"

# --- Task 1: Rolling Update & Rollback ---
echo "Task 1: Zero-Downtime Rolling Update & Rollback (taskpulse-api)"
t1_json="$(kubectl -n "$NS" get deployment taskpulse-api -o json 2>/dev/null || true)"
assert_not_empty "Deployment 'taskpulse-api' exists in '$NS'" "$t1_json" \
  "Create Deployment taskpulse-api in namespace $NS"

if [[ -n "$t1_json" ]]; then
  t1_ready="$(echo "$t1_json" | jq -r '.status.readyReplicas // 0')"
  t1_image="$(echo "$t1_json" | jq -r '.spec.template.spec.containers[] | select(.name=="api") | .image' | head -n1)"
  t1_strategy="$(echo "$t1_json" | jq -r '.spec.strategy.type // ""')"
  t1_surge="$(echo "$t1_json" | jq -r '.spec.strategy.rollingUpdate.maxSurge // ""')"
  t1_unavail="$(echo "$t1_json" | jq -r '.spec.strategy.rollingUpdate.maxUnavailable // ""')"
  t1_rev="$(echo "$t1_json" | jq -r '.metadata.annotations["deployment.kubernetes.io/revision"] // "0"')"

  assert_eq "taskpulse-api has 3 ready replicas" "$t1_ready" "3" \
    "Ensure spec.replicas is 3 and all Pods are Ready"
  assert_eq "taskpulse-api container 'api' runs taskpulse-api:2.0" "$t1_image" "taskpulse-api:2.0" \
    "Roll forward container 'api' from taskpulse-api:1.0 to taskpulse-api:2.0"
  assert_eq "taskpulse-api strategy type is RollingUpdate" "$t1_strategy" "RollingUpdate" \
    "Set spec.strategy.type: RollingUpdate"
  assert_eq "taskpulse-api maxSurge is 1" "$t1_surge" "1" \
    "Set spec.strategy.rollingUpdate.maxSurge: 1"
  assert_eq "taskpulse-api maxUnavailable is 0" "$t1_unavail" "0" \
    "Set spec.strategy.rollingUpdate.maxUnavailable: 0"

  if [[ "$t1_rev" =~ ^[0-9]+$ ]] && (( t1_rev >= 2 )); then
    pass "taskpulse-api rollout revision is >= 2 (current revision: $t1_rev)"
  else
    fail "taskpulse-api rollout revision must be >= 2 (got: '$t1_rev')" \
      "Deploy taskpulse-api:1.0 first, then roll forward to taskpulse-api:2.0"
  fi
fi

# --- Task 2: Blue/Green Cutover ---
echo ""
echo "Task 2: Blue/Green Cutover (taskpulse-green + taskpulse-bg-svc)"
t2_json="$(kubectl -n "$NS" get deployment taskpulse-green -o json 2>/dev/null || true)"
assert_not_empty "Deployment 'taskpulse-green' exists in '$NS'" "$t2_json" \
  "Create Deployment taskpulse-green with 2 replicas of taskpulse-api:2.0"

if [[ -n "$t2_json" ]]; then
  t2_ready="$(echo "$t2_json" | jq -r '.status.readyReplicas // 0')"
  t2_image="$(echo "$t2_json" | jq -r '.spec.template.spec.containers[0].image // ""')"
  t2_lbl_app="$(echo "$t2_json" | jq -r '.spec.template.metadata.labels.app // ""')"
  t2_lbl_slot="$(echo "$t2_json" | jq -r '.spec.template.metadata.labels.slot // ""')"

  assert_eq "taskpulse-green has 2 ready replicas" "$t2_ready" "2" \
    "Set replicas: 2 and wait for Pods to be Ready"
  assert_eq "taskpulse-green runs taskpulse-api:2.0" "$t2_image" "taskpulse-api:2.0" \
    "Use image taskpulse-api:2.0 with imagePullPolicy: IfNotPresent"
  assert_eq "taskpulse-green Pod label app=taskpulse-bg" "$t2_lbl_app" "taskpulse-bg" \
    "Add label app: taskpulse-bg to taskpulse-green Pod template"
  assert_eq "taskpulse-green Pod label slot=green" "$t2_lbl_slot" "green" \
    "Add label slot: green to taskpulse-green Pod template"
fi

bg_svc_json="$(kubectl -n "$NS" get svc taskpulse-bg-svc -o json 2>/dev/null || true)"
assert_not_empty "Service 'taskpulse-bg-svc' exists in '$NS'" "$bg_svc_json" \
  "Run ./setup.sh if taskpulse-bg-svc was accidentally deleted"

if [[ -n "$bg_svc_json" ]]; then
  bg_sel_app="$(echo "$bg_svc_json" | jq -r '.spec.selector.app // ""')"
  bg_sel_slot="$(echo "$bg_svc_json" | jq -r '.spec.selector.slot // ""')"
  bg_ep_count="$(count_ready_endpoints taskpulse-bg-svc)"

  assert_eq "taskpulse-bg-svc selector keeps app=taskpulse-bg" "$bg_sel_app" "taskpulse-bg" \
    "Keep app: taskpulse-bg in spec.selector"
  assert_eq "taskpulse-bg-svc selector switched to slot=green" "$bg_sel_slot" "green" \
    "Patch taskpulse-bg-svc spec.selector.slot from blue to green"
  assert_eq "taskpulse-bg-svc has 2 ready endpoints" "$bg_ep_count" "2" \
    "Verify taskpulse-green Pods are Ready and match taskpulse-bg-svc selector"
fi

# --- Task 3: 80/20 Canary Release ---
echo ""
echo "Task 3: 80/20 Canary Release (taskpulse-stable + taskpulse-canary + taskpulse-canary-svc)"
st_json="$(kubectl -n "$NS" get deployment taskpulse-stable -o json 2>/dev/null || true)"
cn_json="$(kubectl -n "$NS" get deployment taskpulse-canary -o json 2>/dev/null || true)"
cs_json="$(kubectl -n "$NS" get svc taskpulse-canary-svc -o json 2>/dev/null || true)"

assert_not_empty "Deployment 'taskpulse-stable' exists in '$NS'" "$st_json" \
  "Create Deployment taskpulse-stable (4 replicas, taskpulse-api:1.0)"
assert_not_empty "Deployment 'taskpulse-canary' exists in '$NS'" "$cn_json" \
  "Create Deployment taskpulse-canary (1 replica, taskpulse-api:2.0)"
assert_not_empty "Service 'taskpulse-canary-svc' exists in '$NS'" "$cs_json" \
  "Create Service taskpulse-canary-svc selecting app=taskpulse-canary"

if [[ -n "$st_json" ]]; then
  assert_eq "taskpulse-stable has 4 ready replicas" "$(echo "$st_json" | jq -r '.status.readyReplicas // 0')" "4"
  assert_eq "taskpulse-stable runs taskpulse-api:1.0" "$(echo "$st_json" | jq -r '.spec.template.spec.containers[0].image // ""')" "taskpulse-api:1.0"
  assert_eq "taskpulse-stable has label app=taskpulse-canary" "$(echo "$st_json" | jq -r '.spec.template.metadata.labels.app // ""')" "taskpulse-canary"
  assert_eq "taskpulse-stable has label track=stable" "$(echo "$st_json" | jq -r '.spec.template.metadata.labels.track // ""')" "stable"
fi

if [[ -n "$cn_json" ]]; then
  assert_eq "taskpulse-canary has 1 ready replica" "$(echo "$cn_json" | jq -r '.status.readyReplicas // 0')" "1"
  assert_eq "taskpulse-canary runs taskpulse-api:2.0" "$(echo "$cn_json" | jq -r '.spec.template.spec.containers[0].image // ""')" "taskpulse-api:2.0"
  assert_eq "taskpulse-canary has label app=taskpulse-canary" "$(echo "$cn_json" | jq -r '.spec.template.metadata.labels.app // ""')" "taskpulse-canary"
  assert_eq "taskpulse-canary has label track=canary" "$(echo "$cn_json" | jq -r '.spec.template.metadata.labels.track // ""')" "canary"
fi

if [[ -n "$cs_json" ]]; then
  cs_sel_app="$(echo "$cs_json" | jq -r '.spec.selector.app // ""')"
  cs_sel_track="$(echo "$cs_json" | jq -r '.spec.selector.track // ""')"
  cs_port="$(echo "$cs_json" | jq -r '.spec.ports[0].port // ""')"
  cs_tport="$(echo "$cs_json" | jq -r '.spec.ports[0].targetPort // ""')"
  cs_ep_count="$(count_ready_endpoints taskpulse-canary-svc)"

  assert_eq "taskpulse-canary-svc selects app=taskpulse-canary" "$cs_sel_app" "taskpulse-canary"
  assert_eq "taskpulse-canary-svc does not filter by track" "$cs_sel_track" "" \
    "Remove 'track' from taskpulse-canary-svc selector so it matches both stable and canary Pods"
  assert_eq "taskpulse-canary-svc exposes port 80" "$cs_port" "80"
  assert_eq "taskpulse-canary-svc targets port 8080" "$cs_tport" "8080"
  assert_eq "taskpulse-canary-svc has 5 total ready endpoints (4 stable + 1 canary)" "$cs_ep_count" "5" \
    "Verify both Deployments are Ready and match selector app=taskpulse-canary"
fi

lab_summary
