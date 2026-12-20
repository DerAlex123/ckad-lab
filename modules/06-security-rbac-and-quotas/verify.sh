#!/usr/bin/env bash
# Automated verification for Module 06 — Security, RBAC, Quotas, Scheduling & CRDs.
set -uo pipefail

export PATH="$HOME/.local/bin:$PATH"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAB_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=../../scripts/lab-lib.sh
source "$LAB_ROOT/scripts/lab-lib.sh"

NS="ckad-m06"
SA_IMPERSONATE="system:serviceaccount:${NS}:taskpulse-sa"

lab_header "Module 06 Verification — Security, RBAC, Quotas & CRDs ($NS)"

# --- Task 1: Resource Governance ---
echo "Task 1: LimitRange (default-limits) & ResourceQuota (ns-quota)"
lr_json="$(kubectl -n "$NS" get limitrange default-limits -o json 2>/dev/null || true)"
assert_not_empty "LimitRange 'default-limits' exists in '$NS'" "$lr_json" \
  "Create LimitRange default-limits in namespace $NS"

if [[ -n "$lr_json" ]]; then
  lr_req_cpu="$(echo "$lr_json" | jq -r '.spec.limits[] | select(.type=="Container") | .defaultRequest.cpu // ""' | head -n1)"
  lr_req_mem="$(echo "$lr_json" | jq -r '.spec.limits[] | select(.type=="Container") | .defaultRequest.memory // ""' | head -n1)"
  lr_lim_cpu="$(echo "$lr_json" | jq -r '.spec.limits[] | select(.type=="Container") | .default.cpu // ""' | head -n1)"
  lr_lim_mem="$(echo "$lr_json" | jq -r '.spec.limits[] | select(.type=="Container") | .default.memory // ""' | head -n1)"

  assert_eq "LimitRange defaultRequest.cpu is 50m" "$lr_req_cpu" "50m"
  assert_eq "LimitRange defaultRequest.memory is 64Mi" "$lr_req_mem" "64Mi"
  assert_eq "LimitRange default (limit) cpu is 200m" "$lr_lim_cpu" "200m"
  assert_eq "LimitRange default (limit) memory is 128Mi" "$lr_lim_mem" "128Mi"
fi

rq_json="$(kubectl -n "$NS" get resourcequota ns-quota -o json 2>/dev/null || true)"
assert_not_empty "ResourceQuota 'ns-quota' exists in '$NS'" "$rq_json" \
  "Create ResourceQuota ns-quota in namespace $NS"

if [[ -n "$rq_json" ]]; then
  rq_pods="$(echo "$rq_json" | jq -r '.spec.hard.pods // ""')"
  rq_req_cpu="$(echo "$rq_json" | jq -r '.spec.hard["requests.cpu"] // ""')"
  rq_req_mem="$(echo "$rq_json" | jq -r '.spec.hard["requests.memory"] // ""')"
  rq_lim_cpu="$(echo "$rq_json" | jq -r '.spec.hard["limits.cpu"] // ""')"
  rq_lim_mem="$(echo "$rq_json" | jq -r '.spec.hard["limits.memory"] // ""')"

  assert_eq "ResourceQuota hard.pods is 10" "$rq_pods" "10"
  if [[ "$rq_req_cpu" == "1" || "$rq_req_cpu" == "1000m" ]]; then
    pass "ResourceQuota hard['requests.cpu'] is 1 ($rq_req_cpu)"
  else
    fail "ResourceQuota hard['requests.cpu'] (got: '$rq_req_cpu', expected: '1')"
  fi
  assert_eq "ResourceQuota hard['requests.memory'] is 1Gi" "$rq_req_mem" "1Gi"
  if [[ "$rq_lim_cpu" == "2" || "$rq_lim_cpu" == "2000m" ]]; then
    pass "ResourceQuota hard['limits.cpu'] is 2 ($rq_lim_cpu)"
  else
    fail "ResourceQuota hard['limits.cpu'] (got: '$rq_lim_cpu', expected: '2')"
  fi
  assert_eq "ResourceQuota hard['limits.memory'] is 2Gi" "$rq_lim_mem" "2Gi"
fi

# --- Task 2: Least-Privilege RBAC ---
echo ""
echo "Task 2: Least-Privilege RBAC (taskpulse-sa + pod-viewer + taskpulse-sa-viewer)"
assert_cmd "ServiceAccount 'taskpulse-sa' exists in '$NS'" \
  "kubectl -n $NS get serviceaccount taskpulse-sa" \
  "Create ServiceAccount taskpulse-sa in $NS"
assert_cmd "Role 'pod-viewer' exists in '$NS'" \
  "kubectl -n $NS get role pod-viewer" \
  "Create Role pod-viewer granting get,list,watch on pods"
assert_cmd "RoleBinding 'taskpulse-sa-viewer' exists in '$NS'" \
  "kubectl -n $NS get rolebinding taskpulse-sa-viewer" \
  "Bind Role pod-viewer to ServiceAccount taskpulse-sa"

can_get_pods="$(kubectl auth can-i get pods --as="$SA_IMPERSONATE" -n "$NS" 2>/dev/null || true)"
can_list_pods="$(kubectl auth can-i list pods --as="$SA_IMPERSONATE" -n "$NS" 2>/dev/null || true)"
can_watch_pods="$(kubectl auth can-i watch pods --as="$SA_IMPERSONATE" -n "$NS" 2>/dev/null || true)"
can_del_pods="$(kubectl auth can-i delete pods --as="$SA_IMPERSONATE" -n "$NS" 2>/dev/null || true)"
can_get_sec="$(kubectl auth can-i get secrets --as="$SA_IMPERSONATE" -n "$NS" 2>/dev/null || true)"

assert_eq "RBAC allows taskpulse-sa to 'get pods'" "$can_get_pods" "yes"
assert_eq "RBAC allows taskpulse-sa to 'list pods'" "$can_list_pods" "yes"
assert_eq "RBAC allows taskpulse-sa to 'watch pods'" "$can_watch_pods" "yes"
assert_eq "RBAC denies taskpulse-sa from 'delete pods'" "$can_del_pods" "no" \
  "Role pod-viewer must ONLY allow get, list, watch (not delete or *)"
assert_eq "RBAC denies taskpulse-sa from 'get secrets'" "$can_get_sec" "no" \
  "Role pod-viewer must ONLY grant access to resource 'pods'"

# --- Task 3: Hardened & Scheduled Deployment ---
echo ""
echo "Task 3: Hardened & Scheduled Deployment (taskpulse-secure)"
dep_json="$(kubectl -n "$NS" get deployment taskpulse-secure -o json 2>/dev/null || true)"
assert_not_empty "Deployment 'taskpulse-secure' exists in '$NS'" "$dep_json" \
  "Create hardened Deployment taskpulse-secure in namespace $NS"

if [[ -n "$dep_json" ]]; then
  d_ready="$(echo "$dep_json" | jq -r '.status.readyReplicas // 0')"
  d_img="$(echo "$dep_json" | jq -r '.spec.template.spec.containers[0].image // ""')"
  d_sa="$(echo "$dep_json" | jq -r '.spec.template.spec.serviceAccountName // ""')"

  d_nonroot="$(echo "$dep_json" | jq -r '.spec.template.spec.securityContext.runAsNonRoot // ""')"
  d_uid="$(echo "$dep_json" | jq -r '.spec.template.spec.securityContext.runAsUser // ""')"
  d_fsgrp="$(echo "$dep_json" | jq -r '.spec.template.spec.securityContext.fsGroup // ""')"

  d_priv="$(echo "$dep_json" | jq -r '.spec.template.spec.containers[0].securityContext.allowPrivilegeEscalation // ""')"
  d_ro="$(echo "$dep_json" | jq -r '.spec.template.spec.containers[0].securityContext.readOnlyRootFilesystem // ""')"
  d_drop_all="$(echo "$dep_json" | jq -r '[.spec.template.spec.containers[0].securityContext.capabilities.drop[]? | select(. == "ALL")] | length')"

  d_req_cpu="$(echo "$dep_json" | jq -r '.spec.template.spec.containers[0].resources.requests.cpu // ""')"
  d_req_mem="$(echo "$dep_json" | jq -r '.spec.template.spec.containers[0].resources.requests.memory // ""')"
  d_lim_cpu="$(echo "$dep_json" | jq -r '.spec.template.spec.containers[0].resources.limits.cpu // ""')"
  d_lim_mem="$(echo "$dep_json" | jq -r '.spec.template.spec.containers[0].resources.limits.memory // ""')"

  d_data_vol="$(echo "$dep_json" | jq -r '
    (.spec.template.spec.containers[0].volumeMounts[]? | select(.mountPath == "/data") | .name) as $vn
    | .spec.template.spec.volumes[]? | select(.name == $vn and has("emptyDir")) | .name
  ' | head -n1)"

  assert_eq "taskpulse-secure has 1 ready replica" "$d_ready" "1"
  assert_eq "taskpulse-secure uses image taskpulse-api:2.0" "$d_img" "taskpulse-api:2.0"
  assert_eq "taskpulse-secure uses serviceAccountName 'taskpulse-sa'" "$d_sa" "taskpulse-sa"
  assert_eq "Pod securityContext.runAsNonRoot is true" "$d_nonroot" "true"
  assert_eq "Pod securityContext.runAsUser is 1000" "$d_uid" "1000"
  assert_eq "Pod securityContext.fsGroup is 1000" "$d_fsgrp" "1000"
  assert_eq "Container allowPrivilegeEscalation is false" "$d_priv" "false"
  assert_eq "Container readOnlyRootFilesystem is true" "$d_ro" "true"
  assert_eq "Container capabilities.drop includes ALL" "$d_drop_all" "1"
  assert_eq "Container requests.cpu is 50m" "$d_req_cpu" "50m"
  assert_eq "Container requests.memory is 64Mi" "$d_req_mem" "64Mi"
  assert_eq "Container limits.cpu is 200m" "$d_lim_cpu" "200m"
  assert_eq "Container limits.memory is 128Mi" "$d_lim_mem" "128Mi"
  assert_not_empty "emptyDir volume is mounted at /data" "$d_data_vol" \
    "Mount an emptyDir volume at /data so /tasks writes succeed with readOnlyRootFilesystem: true"

  # Check nodeAffinity placement on tier=backend node
  sel="$(echo "$dep_json" | jq -r '.spec.selector.matchLabels | to_entries | map("\(.key)=\(.value)") | join(",")')"
  pod_node="$(kubectl -n "$NS" get pods -l "$sel" -o jsonpath='{.items[0].spec.nodeName}' 2>/dev/null || true)"
  node_tier=""
  if [[ -n "$pod_node" ]]; then
    node_tier="$(kubectl get node "$pod_node" -o jsonpath='{.metadata.labels.tier}' 2>/dev/null || true)"
  fi
  assert_eq "taskpulse-secure Pod is scheduled on a node with label tier=backend (node: ${pod_node:-none})" "$node_tier" "backend" \
    "Add requiredDuringSchedulingIgnoredDuringExecution nodeAffinity for tier In [backend]"

  # Live runtime verification of read-only rootfs and writable /data
  if [[ "$d_ready" == "1" ]]; then
    if kubectl -n "$NS" exec deploy/taskpulse-secure -- touch /test-ro >/dev/null 2>&1; then
      fail "Root filesystem should be read-only (touch /test-ro unexpectedly succeeded!)"
    else
      pass "Root filesystem is read-only (touch /test-ro rejected as expected)"
    fi

    post_status="$(kubectl -n "$NS" exec deploy/taskpulse-secure -- python3 -c "
import urllib.request, json
req = urllib.request.Request(
    'http://127.0.0.1:8080/tasks',
    data=json.dumps({'title': 'verify-m06-write'}).encode(),
    headers={'Content-Type': 'application/json'}
)
print(urllib.request.urlopen(req).status)
" 2>/dev/null || true)"
    assert_eq "Live POST /tasks writes cleanly to /data (HTTP 201)" "$post_status" "201" \
      "Ensure emptyDir is mounted at /data and fsGroup: 1000 is set"
  fi
fi

# --- Task 4: CRD Discovery & Usage ---
echo ""
echo "Task 4: Custom Resource (AppRelease taskpulse-v2)"
ar_json="$(kubectl -n "$NS" get apprelease taskpulse-v2 -o json 2>/dev/null || true)"
assert_not_empty "AppRelease 'taskpulse-v2' exists in '$NS'" "$ar_json" \
  "Create AppRelease taskpulse-v2 in namespace $NS using apiVersion: taskpulse.io/v1alpha1"

if [[ -n "$ar_json" ]]; then
  assert_eq "AppRelease spec.appName is 'taskpulse-api'" "$(echo "$ar_json" | jq -r '.spec.appName // ""')" "taskpulse-api"
  assert_eq "AppRelease spec.version is '2.0.0'" "$(echo "$ar_json" | jq -r '.spec.version // ""')" "2.0.0"
  assert_eq "AppRelease spec.replicas is 3" "$(echo "$ar_json" | jq -r '.spec.replicas // ""')" "3"
  assert_eq "AppRelease spec.channel is 'stable'" "$(echo "$ar_json" | jq -r '.spec.channel // ""')" "stable"
fi

lab_summary
