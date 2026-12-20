#!/usr/bin/env bash
# Verification script for Module 02: Config, Secrets & Storage
set -uo pipefail

export PATH="$HOME/.local/bin:$PATH"
LAB_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$LAB_ROOT/scripts/lab-lib.sh"

NS="ckad-m02"

lab_header "Verifying Module 02: Config, Secrets & Storage ($NS)"

# 1. ConfigMap checks
cm_env="$(kubectl -n "$NS" get cm taskpulse-config -o jsonpath='{.data.APP_ENV}' 2>/dev/null || true)"
cm_msg="$(kubectl -n "$NS" get cm taskpulse-config -o jsonpath='{.data.message\.txt}' 2>/dev/null || true)"
assert_eq "ConfigMap 'taskpulse-config' has APP_ENV=staging" "$cm_env" "staging" \
  "Create ConfigMap 'taskpulse-config' in '$NS' with APP_ENV=staging."
assert_contains "ConfigMap 'taskpulse-config' has message.txt='Hello from CKAD ConfigMap!'" "$cm_msg" "Hello from CKAD ConfigMap!" \
  "Add key 'message.txt' with value 'Hello from CKAD ConfigMap!' to ConfigMap 'taskpulse-config'."

# 2. Secret checks
sec_type="$(kubectl -n "$NS" get secret taskpulse-secret -o jsonpath='{.type}' 2>/dev/null || true)"
sec_b64="$(kubectl -n "$NS" get secret taskpulse-secret -o jsonpath='{.data.api-token}' 2>/dev/null || true)"
sec_val=""
if [[ -n "$sec_b64" ]]; then
  sec_val="$(echo "$sec_b64" | base64 -d 2>/dev/null || true)"
fi
assert_eq "Secret 'taskpulse-secret' has type 'Opaque'" "$sec_type" "Opaque" \
  "Create an Opaque (generic) Secret named 'taskpulse-secret' in '$NS'."
assert_eq "Secret 'taskpulse-secret' key 'api-token' decodes to 'ckad-super-token-2026'" "$sec_val" "ckad-super-token-2026" \
  "Set '--from-literal=api-token=ckad-super-token-2026' on Secret 'taskpulse-secret'."

# 3. PVC checks
pvc_phase="$(kubectl -n "$NS" get pvc taskpulse-data-pvc -o jsonpath='{.status.phase}' 2>/dev/null || true)"
pvc_mode="$(kubectl -n "$NS" get pvc taskpulse-data-pvc -o jsonpath='{.spec.accessModes[0]}' 2>/dev/null || true)"
pvc_req="$(kubectl -n "$NS" get pvc taskpulse-data-pvc -o jsonpath='{.spec.resources.requests.storage}' 2>/dev/null || true)"
assert_eq "PVC 'taskpulse-data-pvc' has accessMode 'ReadWriteOnce'" "$pvc_mode" "ReadWriteOnce" \
  "Set spec.accessModes: [ReadWriteOnce] on PVC 'taskpulse-data-pvc'."
assert_eq "PVC 'taskpulse-data-pvc' requests '100Mi'" "$pvc_req" "100Mi" \
  "Set spec.resources.requests.storage: 100Mi on PVC 'taskpulse-data-pvc'."
assert_eq "PVC 'taskpulse-data-pvc' is Bound" "$pvc_phase" "Bound" \
  "Remember: 'standard' uses WaitForFirstConsumer—the PVC transitions to Bound once Pod 'taskpulse-api' mounts it."

# 4. Pod Ready check
assert_pod_ready "$NS" "taskpulse-api" \
  "Create Pod 'taskpulse-api' mounting ConfigMap, Secret, and PVC. Check 'kubectl -n $NS describe pod taskpulse-api'."

# 5. Live GET / check (environment + ConfigMap greeting message)
root_resp="$(kubectl -n "$NS" exec taskpulse-api -- python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/', timeout=5).read().decode())" 2>/dev/null || true)"
assert_contains "Live GET / returns environment 'staging'" "$root_resp" '"environment": "staging"' \
  "Wire env APP_ENV via configMapKeyRef from 'taskpulse-config'."
assert_contains "Live GET / returns greeting 'Hello from CKAD ConfigMap!'" "$root_resp" "Hello from CKAD ConfigMap!" \
  "Mount ConfigMap 'taskpulse-config' key 'message.txt' at '/etc/taskpulse/message.txt'."

# 6. Live GET /secret-check
sec_resp="$(kubectl -n "$NS" exec taskpulse-api -- python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/secret-check', timeout=5).read().decode())" 2>/dev/null || true)"
assert_contains "Live GET /secret-check reports configured: true" "$sec_resp" '"configured": true' \
  "Wire env API_TOKEN via secretKeyRef (key: api-token) from 'taskpulse-secret'."
assert_contains "Live GET /secret-check reports source: env" "$sec_resp" '"source": "env"' \
  "Inject API_TOKEN as an environment variable using secretKeyRef."

# 7. Live POST /tasks + GET /tasks persistence check on /data PVC
probe_title="verify-pvc-write-check"
post_resp="$(kubectl -n "$NS" exec taskpulse-api -- python3 -c "
import urllib.request, json
req = urllib.request.Request(
    'http://127.0.0.1:8080/tasks',
    data=json.dumps({'title': '${probe_title}'}).encode(),
    headers={'Content-Type': 'application/json'},
    method='POST'
)
resp = urllib.request.urlopen(req, timeout=5)
print(resp.status, resp.read().decode())
" 2>/dev/null || true)"

assert_contains "Live POST /tasks writes to /data PVC (HTTP 201)" "$post_resp" "201 " \
  "If POST /tasks returned 500 Permission denied, set pod.spec.securityContext.fsGroup: 1000 so UID 1000 can write to /data!"

get_tasks_resp="$(kubectl -n "$NS" exec taskpulse-api -- python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/tasks', timeout=5).read().decode())" 2>/dev/null || true)"
assert_contains "Live GET /tasks reads persisted task back from /data/tasks.json" "$get_tasks_resp" "$probe_title" \
  "Verify PVC 'taskpulse-data-pvc' is mounted at '/data' and writable by UID 1000."

assert_cmd "File '/data/tasks.json' exists inside Pod 'taskpulse-api'" \
  "kubectl -n '$NS' exec taskpulse-api -- test -s /data/tasks.json" \
  "Check volumeMounts for '/data' and fsGroup: 1000."

lab_summary
