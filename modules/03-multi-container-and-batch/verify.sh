#!/usr/bin/env bash
# Verification script for Module 03: Multi-Container Pods & Batch Workloads
set -uo pipefail

export PATH="$HOME/.local/bin:$PATH"
LAB_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$LAB_ROOT/scripts/lab-lib.sh"

NS="ckad-m03"

lab_header "Verifying Module 03: Multi-Container & Batch ($NS)"

# --- Task 1: taskpulse-stack (Init Container + Sidecar) ---
assert_pod_ready "$NS" "taskpulse-stack" \
  "Create Pod 'taskpulse-stack' in '$NS'. Check 'kubectl -n $NS describe pod taskpulse-stack'."

seed_reason="$(kubectl -n "$NS" get pod taskpulse-stack -o jsonpath='{.status.initContainerStatuses[?(@.name=="seed-data")].state.terminated.reason}' 2>/dev/null || true)"
assert_eq "InitContainer 'seed-data' completed cleanly" "$seed_reason" "Completed" \
  "Ensure initContainer 'seed-data' runs 'taskpulse-worker:1.0' with args ['--mode=seed', '--data-dir=/data'] mounting data-vol at /data."

api_ready="$(kubectl -n "$NS" get pod taskpulse-stack -o jsonpath='{.status.containerStatuses[?(@.name=="api")].ready}' 2>/dev/null || true)"
assert_eq "Main container 'api' is running and ready" "$api_ready" "true" \
  "Check 'kubectl -n $NS logs taskpulse-stack -c api'."

# Support BOTH classic sidecar (status.containerStatuses) AND native sidecar (status.initContainerStatuses with restartPolicy: Always)
sidecar_classic="$(kubectl -n "$NS" get pod taskpulse-stack -o jsonpath='{.status.containerStatuses[?(@.name=="log-shipper")].ready}' 2>/dev/null || true)"
sidecar_native_started="$(kubectl -n "$NS" get pod taskpulse-stack -o jsonpath='{.status.initContainerStatuses[?(@.name=="log-shipper")].started}' 2>/dev/null || true)"
sidecar_native_ready="$(kubectl -n "$NS" get pod taskpulse-stack -o jsonpath='{.status.initContainerStatuses[?(@.name=="log-shipper")].ready}' 2>/dev/null || true)"

if [[ "$sidecar_classic" == "true" ]]; then
  pass "Sidecar container 'log-shipper' is running (classic sidecar in spec.containers)"
elif [[ "$sidecar_native_started" == "true" || "$sidecar_native_ready" == "true" ]]; then
  pass "Sidecar container 'log-shipper' is running (native sidecar in spec.initContainers with restartPolicy: Always)"
else
  fail "Sidecar container 'log-shipper' is running" \
    "Add 'log-shipper' (busybox:1.36) in spec.containers OR in spec.initContainers with restartPolicy: Always."
fi

# Live GET /tasks check (confirms seed-data populated /data/tasks.json AND writes a request log line)
tasks_resp="$(kubectl -n "$NS" exec taskpulse-stack -c api -- python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/tasks', timeout=5).read().decode())" 2>/dev/null || true)"
assert_contains "GET /tasks on 'taskpulse-stack' returns 2 seeded tasks (count: 2)" "$tasks_resp" '"count": 2' \
  "Ensure both 'seed-data' and 'api' mount the SAME shared emptyDir volume at '/data'."

# Brief pause so tail -f flushes the latest log line
sleep 1
shipper_logs="$(kubectl -n "$NS" logs taskpulse-stack -c log-shipper --tail=50 2>/dev/null || true)"
assert_contains "Sidecar 'log-shipper' logs contain '[taskpulse-api'" "$shipper_logs" "[taskpulse-api" \
  "Ensure 'api' sets LOG_FILE=/var/log/taskpulse/api.log, both containers share 'log-vol' at /var/log/taskpulse, and UID 1000 can write api.log (set pod securityContext runAsUser: 1000)."

# --- Task 2: DaemonSet node-monitor ---
ds_ready="$(kubectl -n "$NS" get ds node-monitor -o jsonpath='{.status.numberReady}' 2>/dev/null || echo 0)"
if [[ "${ds_ready:-0}" -ge 2 ]]; then
  pass "DaemonSet 'node-monitor' has >= 2 ready pods across worker nodes (ready=$ds_ready)"
else
  fail "DaemonSet 'node-monitor' has >= 2 ready pods across worker nodes (got: '${ds_ready:-0}')" \
    "Create DaemonSet 'node-monitor' in '$NS' using busybox:1.36. Check 'kubectl -n $NS describe ds node-monitor'."
fi

# --- Task 3: Parallel Job taskpulse-batch ---
job_comp="$(kubectl -n "$NS" get job taskpulse-batch -o jsonpath='{.spec.completions}' 2>/dev/null || true)"
job_par="$(kubectl -n "$NS" get job taskpulse-batch -o jsonpath='{.spec.parallelism}' 2>/dev/null || true)"
job_bo="$(kubectl -n "$NS" get job taskpulse-batch -o jsonpath='{.spec.backoffLimit}' 2>/dev/null || true)"
job_succ="$(kubectl -n "$NS" get job taskpulse-batch -o jsonpath='{.status.succeeded}' 2>/dev/null || true)"

assert_eq "Job 'taskpulse-batch' specifies completions=4" "$job_comp" "4" \
  "Set spec.completions: 4 on Job 'taskpulse-batch'."
assert_eq "Job 'taskpulse-batch' specifies parallelism=2" "$job_par" "2" \
  "Set spec.parallelism: 2 on Job 'taskpulse-batch'."
assert_eq "Job 'taskpulse-batch' specifies backoffLimit=3" "$job_bo" "3" \
  "Set spec.backoffLimit: 3 on Job 'taskpulse-batch'."
assert_eq "Job 'taskpulse-batch' reached 4 succeeded completions" "$job_succ" "4" \
  "Wait a few seconds for all 4 pods to finish, or inspect 'kubectl -n $NS describe job taskpulse-batch'."

# --- Task 4: CronJob taskpulse-reporter ---
cj_sched="$(kubectl -n "$NS" get cronjob taskpulse-reporter -o jsonpath='{.spec.schedule}' 2>/dev/null || true)"
cj_succ_lim="$(kubectl -n "$NS" get cronjob taskpulse-reporter -o jsonpath='{.spec.successfulJobsHistoryLimit}' 2>/dev/null || true)"
cj_fail_lim="$(kubectl -n "$NS" get cronjob taskpulse-reporter -o jsonpath='{.spec.failedJobsHistoryLimit}' 2>/dev/null || true)"
cj_conc="$(kubectl -n "$NS" get cronjob taskpulse-reporter -o jsonpath='{.spec.concurrencyPolicy}' 2>/dev/null || true)"

assert_eq "CronJob 'taskpulse-reporter' schedule is '*/5 * * * *'" "$cj_sched" "*/5 * * * *" \
  "Set spec.schedule: '*/5 * * * *' on CronJob 'taskpulse-reporter'."
assert_eq "CronJob 'taskpulse-reporter' successfulJobsHistoryLimit is 2" "$cj_succ_lim" "2" \
  "Set spec.successfulJobsHistoryLimit: 2."
assert_eq "CronJob 'taskpulse-reporter' failedJobsHistoryLimit is 1" "$cj_fail_lim" "1" \
  "Set spec.failedJobsHistoryLimit: 1."
assert_eq "CronJob 'taskpulse-reporter' concurrencyPolicy is 'Forbid'" "$cj_conc" "Forbid" \
  "Set spec.concurrencyPolicy: Forbid."

lab_summary
