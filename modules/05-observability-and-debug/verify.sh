#!/usr/bin/env bash
# Automated verification for Module 05 — Observability, Health Probes, Debugging & API Deprecations.
set -uo pipefail

export PATH="$HOME/.local/bin:$PATH"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAB_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=../../scripts/lab-lib.sh
source "$LAB_ROOT/scripts/lab-lib.sh"

NS="ckad-m05"

lab_header "Module 05 Verification — Observability & Debugging ($NS)"

# --- Task 1: Health Probes ---
echo "Task 1: Startup, Readiness & Liveness Probes (taskpulse-probed)"
p_json="$(kubectl -n "$NS" get deployment taskpulse-probed -o json 2>/dev/null || true)"
assert_not_empty "Deployment 'taskpulse-probed' exists in '$NS'" "$p_json" \
  "Create Deployment taskpulse-probed with 2 replicas and startup/readiness/liveness probes"

if [[ -n "$p_json" ]]; then
  p_ready="$(echo "$p_json" | jq -r '.status.readyReplicas // 0')"
  p_delay="$(echo "$p_json" | jq -r '.spec.template.spec.containers[0].env[]? | select(.name=="STARTUP_DELAY_SEC") | .value' | head -n1)"
  p_startup_path="$(echo "$p_json" | jq -r '.spec.template.spec.containers[0].startupProbe.httpGet.path // ""')"
  p_ready_path="$(echo "$p_json" | jq -r '.spec.template.spec.containers[0].readinessProbe.httpGet.path // ""')"
  p_live_path="$(echo "$p_json" | jq -r '.spec.template.spec.containers[0].livenessProbe.httpGet.path // ""')"

  assert_eq "taskpulse-probed has 2 ready replicas" "$p_ready" "2" \
    "Ensure replicas: 2 and probes pass against port 8080"
  assert_eq "taskpulse-probed sets env STARTUP_DELAY_SEC=3" "$p_delay" "3" \
    "Add env STARTUP_DELAY_SEC with value \"3\""
  assert_eq "taskpulse-probed startupProbe targets /readyz" "$p_startup_path" "/readyz" \
    "Configure startupProbe.httpGet.path: /readyz on port 8080"
  assert_eq "taskpulse-probed readinessProbe targets /readyz" "$p_ready_path" "/readyz" \
    "Configure readinessProbe.httpGet.path: /readyz on port 8080"
  assert_eq "taskpulse-probed livenessProbe targets /healthz" "$p_live_path" "/healthz" \
    "Configure livenessProbe.httpGet.path: /healthz on port 8080"
fi

# --- Task 2: Fix All 4 Broken Pods ---
echo ""
echo "Task 2: Diagnose & Fix All 4 Broken Pods"
assert_pod_ready "$NS" "broken-image"  "Fix the image tag typo (taskpulse-api:1.0) on pod broken-image"
assert_pod_ready "$NS" "broken-crash"  "Remove the bad command override on pod broken-crash and recreate it"
assert_pod_ready "$NS" "broken-config" "Create missing ConfigMap 'missing-cfg' in $NS (or fix envFrom)"
assert_pod_ready "$NS" "broken-oom"    "Raise memory limit on pod broken-oom (e.g. 128Mi) and recreate it"

# --- Task 3: Metrics & Logs ---
echo ""
echo "Task 3: Live Metrics (/tmp/m05-top.txt) & Filtered Logs (/tmp/m05-logs.txt)"
if [[ -s /tmp/m05-top.txt ]]; then
  top_content="$(cat /tmp/m05-top.txt)"
  if echo "$top_content" | grep -qE '(Mi|Ki)' && echo "$top_content" | grep -qE '(taskpulse-probed|broken-)'; then
    pass "/tmp/m05-top.txt contains live kubectl top pods output for '$NS'"
  else
    fail "/tmp/m05-top.txt does not look like valid 'kubectl top pods -n $NS' output" \
      "Run: kubectl top pods -n $NS > /tmp/m05-top.txt"
  fi
else
  fail "/tmp/m05-top.txt is missing or empty" \
    "Run: kubectl top pods -n $NS > /tmp/m05-top.txt"
fi

if [[ -s /tmp/m05-logs.txt ]]; then
  logs_content="$(cat /tmp/m05-logs.txt)"
  assert_contains "/tmp/m05-logs.txt contains 'Starting TaskPulse API'" "$logs_content" "Starting TaskPulse API" \
    "Run: kubectl -n $NS logs -l app=taskpulse-probed | grep 'Starting TaskPulse API' > /tmp/m05-logs.txt"
else
  fail "/tmp/m05-logs.txt is missing or empty" \
    "Run: kubectl -n $NS logs -l app=taskpulse-probed | grep 'Starting TaskPulse API' > /tmp/m05-logs.txt"
fi

# --- Task 4: API Deprecation Migration ---
echo ""
echo "Task 4: API Deprecation Migration (CronJob legacy-cleanup in batch/v1)"
cj_json="$(kubectl -n "$NS" get cronjob.v1.batch legacy-cleanup -o json 2>/dev/null || true)"
assert_not_empty "CronJob 'legacy-cleanup' exists in '$NS'" "$cj_json" \
  "Migrate starter/legacy-cronjob.yaml from batch/v1beta1 to batch/v1 and apply it"

if [[ -n "$cj_json" ]]; then
  cj_api="$(echo "$cj_json" | jq -r '.apiVersion // ""')"
  assert_eq "CronJob 'legacy-cleanup' uses apiVersion batch/v1" "$cj_api" "batch/v1" \
    "Ensure apiVersion is set to batch/v1"
fi

lab_summary
