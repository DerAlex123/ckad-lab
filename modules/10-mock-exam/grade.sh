#!/usr/bin/env bash
# Automated 100-point weighted CKAD Mock Exam grader across Q01–Q16.
set -uo pipefail
export PATH="$HOME/.local/bin:$PATH"

SCORE=0
TOTAL=100
D1=0; D2=0; D3=0; D4=0; D5=0

record() {
  local qid="$1" domain="$2" pts="$3" ok="$4" detail="$5"
  if [[ "$ok" == "1" ]]; then
    SCORE=$((SCORE + pts))
    case "$domain" in
      1) D1=$((D1 + pts)) ;;
      2) D2=$((D2 + pts)) ;;
      3) D3=$((D3 + pts)) ;;
      4) D4=$((D4 + pts)) ;;
      5) D5=$((D5 + pts)) ;;
    esac
    printf "  \033[0;32m[PASS +%2d]\033[0m %s — %s\n" "$pts" "$qid" "$detail"
  else
    printf "  \033[0;31m[FAIL  0/%2d]\033[0m %s — %s\n" "$pts" "$qid" "$detail"
  fi
}

echo -e "\n=== CKAD Mock Exam Automated Grader (v1.37) ===\n"

# Q01 (6 pts, D1): Custom image build + tar export + running Pod
q01_ok=0
if docker image inspect ckad-exam-api:1.0 >/dev/null 2>&1 \
  && [[ -s /tmp/exam-q01-image.tar ]] \
  && [[ "$(docker image inspect -f '{{.Config.User}}' ckad-exam-api:1.0)" == "1000"* ]] \
  && [[ "$(kubectl -n exam-q01 get pod exam-api -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null)" == "True" ]]; then
  resp="$(kubectl -n exam-q01 exec exam-api -- python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/').read().decode())" 2>/dev/null || true)"
  [[ "$resp" == *'"version": "exam-1.0"'* ]] && q01_ok=1
fi
record "Q01" 1 6 "$q01_ok" "Build ckad-exam-api:1.0 (UID 1000, exam-1.0), export tar, run exam-api"

# Q02 (8 pts, D1): PVC + InitContainer + API + Sidecar
q02_ok=0
pvc_phase="$(kubectl -n exam-q02 get pvc exam-data-pvc -o jsonpath='{.status.phase}' 2>/dev/null || true)"
pod_ready="$(kubectl -n exam-q02 get pod pulse-combo -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)"
init_ok="$(kubectl -n exam-q02 get pod pulse-combo -o jsonpath='{.status.initContainerStatuses[?(@.name=="seeder")].state.terminated.reason}' 2>/dev/null || true)"
if [[ "$pvc_phase" == "Bound" && "$pod_ready" == "True" && "$init_ok" == "Completed" ]]; then
  tasks_json="$(kubectl -n exam-q02 exec pulse-combo -c api -- python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/tasks').read().decode())" 2>/dev/null || true)"
  sidecar_logs="$(kubectl -n exam-q02 logs pulse-combo -c streamer --tail=10 2>/dev/null || true)"
  [[ "$tasks_json" == *'"count": 2'* && "$sidecar_logs" == *"[taskpulse-api"* ]] && q02_ok=1
fi
record "Q02" 1 8 "$q02_ok" "PVC + initContainer seeder + api + log-streaming sidecar"

# Q03 (6 pts, D1): CronJob + manual Job completion
q03_ok=0
cj_sched="$(kubectl -n exam-q03 get cronjob nightly-report -o jsonpath='{.spec.schedule}' 2>/dev/null || true)"
cj_pol="$(kubectl -n exam-q03 get cronjob nightly-report -o jsonpath='{.spec.concurrencyPolicy}' 2>/dev/null || true)"
job_done="$(kubectl -n exam-q03 get job nightly-report-manual -o jsonpath='{.status.succeeded}' 2>/dev/null || true)"
[[ "$cj_sched" == "*/10 * * * *" && "$cj_pol" == "Forbid" && "$job_done" == "1" ]] && q03_ok=1
record "Q03" 1 6 "$q03_ok" "CronJob nightly-report (*/10, Forbid) + manual Job succeeded"

# Q04 (6 pts, D2): Rolling update web-api -> v2.0, 3 replicas, maxSurge=1, maxUnavailable=0
q04_ok=0
img="$(kubectl -n exam-q04 get deploy web-api -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null || true)"
rdy="$(kubectl -n exam-q04 get deploy web-api -o jsonpath='{.status.readyReplicas}' 2>/dev/null || true)"
ms="$(kubectl -n exam-q04 get deploy web-api -o jsonpath='{.spec.strategy.rollingUpdate.maxSurge}' 2>/dev/null || true)"
mu="$(kubectl -n exam-q04 get deploy web-api -o jsonpath='{.spec.strategy.rollingUpdate.maxUnavailable}' 2>/dev/null || true)"
rev="$(kubectl -n exam-q04 get deploy web-api -o jsonpath='{.metadata.annotations.deployment\.kubernetes\.io/revision}' 2>/dev/null || echo 0)"
[[ "$img" == "taskpulse-api:2.0" && "$rdy" == "3" && "$ms" == "1" && "$mu" == "0" && "${rev:-0}" -ge 2 ]] && q04_ok=1
record "Q04" 2 6 "$q04_ok" "RollingUpdate web-api to v2.0 (3 ready, surge=1, unavail=0, rev>=2)"

# Q05 (6 pts, D2): 80/20 Canary shop-canary (1 ready, v2.0) + 5 total endpoints on shop-svc
q05_ok=0
c_img="$(kubectl -n exam-q05 get deploy shop-canary -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null || true)"
c_rdy="$(kubectl -n exam-q05 get deploy shop-canary -o jsonpath='{.status.readyReplicas}' 2>/dev/null || true)"
eps="$(kubectl -n exam-q05 get endpointslices -l kubernetes.io/service-name=shop-svc -o jsonpath='{.items[*].endpoints[?(@.conditions.ready==true)].addresses[*]}' 2>/dev/null | wc -w | tr -d ' ')"
[[ "$c_img" == "taskpulse-api:2.0" && "$c_rdy" == "1" && "$eps" == "5" ]] && q05_ok=1
record "Q05" 2 6 "$q05_ok" "Canary Deployment shop-canary (v2.0) sharing shop-svc (5 endpoints)"

# Q06 (4 pts, D2): Helm upgrade exam-app to v2.0, 2 replicas, rev >= 2
q06_ok=0
h_rev="$(helm status exam-app -n exam-q06 -o json 2>/dev/null | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('version',0))" 2>/dev/null || echo 0)"
h_img="$(kubectl -n exam-q06 get deploy exam-app-api -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null || true)"
h_rdy="$(kubectl -n exam-q06 get deploy exam-app-api -o jsonpath='{.status.readyReplicas}' 2>/dev/null || true)"
[[ "${h_rev:-0}" -ge 2 && "$h_img" == "taskpulse-api:2.0" && "$h_rdy" == "2" ]] && q06_ok=1
record "Q06" 2 4 "$q06_ok" "Helm release exam-app upgraded to v2.0, 2 ready replicas (rev>=2)"

# Q07 (4 pts, D2): Kustomize prod overlay prod-taskpulse-api (2 replicas, v2.0)
q07_ok=0
k_img="$(kubectl -n exam-q07 get deploy prod-taskpulse-api -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null || true)"
k_rdy="$(kubectl -n exam-q07 get deploy prod-taskpulse-api -o jsonpath='{.status.readyReplicas}' 2>/dev/null || true)"
[[ "$k_img" == "taskpulse-api:2.0" && "$k_rdy" == "2" ]] && q07_ok=1
record "Q07" 2 4 "$q07_ok" "Kustomize prod overlay prod-taskpulse-api (v2.0, 2 ready)"

# Q08 (5 pts, D3): Readiness (/readyz) & Liveness (/healthz) probes on probed-api
q08_ok=0
rp="$(kubectl -n exam-q08 get deploy probed-api -o jsonpath='{.spec.template.spec.containers[0].readinessProbe.httpGet.path}' 2>/dev/null || true)"
lp="$(kubectl -n exam-q08 get deploy probed-api -o jsonpath='{.spec.template.spec.containers[0].livenessProbe.httpGet.path}' 2>/dev/null || true)"
pr="$(kubectl -n exam-q08 get deploy probed-api -o jsonpath='{.status.readyReplicas}' 2>/dev/null || true)"
[[ "$rp" == "/readyz" && "$lp" == "/healthz" && "$pr" == "1" ]] && q08_ok=1
record "Q08" 3 5 "$q08_ok" "probed-api has readinessProbe /readyz & livenessProbe /healthz"

# Q09 (5 pts, D3): Both broken-cfg and broken-oom are Ready
q09_ok=0
r1="$(kubectl -n exam-q09 get pod broken-cfg -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)"
r2="$(kubectl -n exam-q09 get pod broken-oom -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)"
[[ "$r1" == "True" && "$r2" == "True" ]] && q09_ok=1
record "Q09" 3 5 "$q09_ok" "Fixed broken-cfg and broken-oom pods (both Ready)"

# Q10 (5 pts, D3): Migrated CronJob audit-cron in batch/v1
q10_ok=0
cj_ver="$(kubectl -n exam-q10 get cronjob.v1.batch audit-cron -o jsonpath='{.apiVersion}' 2>/dev/null || true)"
[[ "$cj_ver" == "batch/v1" ]] && q10_ok=1
record "Q10" 3 5 "$q10_ok" "Deprecated CronJob migrated to batch/v1 as audit-cron"

# Q11 (6 pts, D4): ConfigMap + Secret consumed by cfg-api
q11_ok=0
if [[ "$(kubectl -n exam-q11 get pod cfg-api -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null)" == "True" ]]; then
  root_out="$(kubectl -n exam-q11 exec cfg-api -- python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/').read().decode())" 2>/dev/null || true)"
  sec_out="$(kubectl -n exam-q11 exec cfg-api -- python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/secret-check').read().decode())" 2>/dev/null || true)"
  [[ "$root_out" == *'"environment": "prod"'* && "$root_out" == *'"CKAD Exam Live"'* && "$sec_out" == *'"configured": true'* ]] && q11_ok=1
fi
record "Q11" 4 6 "$q11_ok" "cfg-api consumes ConfigMap (env+file) and Secret (API_TOKEN)"

# Q12 (7 pts, D4): ServiceAccount + Role (get,list pods only) + RoleBinding + Pod
q12_ok=0
sa_pod="$(kubectl -n exam-q12 get pod monitor-pod -o jsonpath='{.spec.serviceAccountName}' 2>/dev/null || true)"
can_get="$(kubectl auth can-i get pods --as=system:serviceaccount:exam-q12:monitor-sa -n exam-q12 2>/dev/null || true)"
can_list="$(kubectl auth can-i list pods --as=system:serviceaccount:exam-q12:monitor-sa -n exam-q12 2>/dev/null || true)"
can_del="$(kubectl auth can-i delete pods --as=system:serviceaccount:exam-q12:monitor-sa -n exam-q12 2>/dev/null || true)"
can_sec="$(kubectl auth can-i get secrets --as=system:serviceaccount:exam-q12:monitor-sa -n exam-q12 2>/dev/null || true)"
[[ "$sa_pod" == "monitor-sa" && "$can_get" == "yes" && "$can_list" == "yes" && "$can_del" == "no" && "$can_sec" == "no" ]] && q12_ok=1
record "Q12" 4 7 "$q12_ok" "Least-privilege RBAC (monitor-sa can get/list pods only)"

# Q13 (7 pts, D4): ResourceQuota + hardened SecurityContext Pod
q13_ok=0
rq_pods="$(kubectl -n exam-q13 get resourcequota exam-quota -o jsonpath='{.spec.hard.pods}' 2>/dev/null || true)"
h_ready="$(kubectl -n exam-q13 get pod hardened-api -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)"
h_nonroot="$(kubectl -n exam-q13 get pod hardened-api -o jsonpath='{.spec.securityContext.runAsNonRoot}' 2>/dev/null || true)"
h_ro="$(kubectl -n exam-q13 get pod hardened-api -o jsonpath='{.spec.containers[0].securityContext.readOnlyRootFilesystem}' 2>/dev/null || true)"
h_pe="$(kubectl -n exam-q13 get pod hardened-api -o jsonpath='{.spec.containers[0].securityContext.allowPrivilegeEscalation}' 2>/dev/null || true)"
h_drop="$(kubectl -n exam-q13 get pod hardened-api -o jsonpath='{.spec.containers[0].securityContext.capabilities.drop[*]}' 2>/dev/null || true)"
[[ "$rq_pods" == "5" && "$h_ready" == "True" && "$h_nonroot" == "true" && "$h_ro" == "true" && "$h_pe" == "false" && "$h_drop" == *"ALL"* ]] && q13_ok=1
record "Q13" 4 7 "$q13_ok" "ResourceQuota exam-quota + hardened non-root read-only Pod"

# Q14 (5 pts, D4): AppRelease CRD instance exam-release
q14_ok=0
ar_app="$(kubectl -n exam-q14 get apprelease exam-release -o jsonpath='{.spec.appName}' 2>/dev/null || true)"
ar_ver="$(kubectl -n exam-q14 get apprelease exam-release -o jsonpath='{.spec.version}' 2>/dev/null || true)"
ar_rep="$(kubectl -n exam-q14 get apprelease exam-release -o jsonpath='{.spec.replicas}' 2>/dev/null || true)"
ar_ch="$(kubectl -n exam-q14 get apprelease exam-release -o jsonpath='{.spec.channel}' 2>/dev/null || true)"
[[ "$ar_app" == "checkout" && "$ar_ver" == "3.1.0" && "$ar_rep" == "2" && "$ar_ch" == "canary" ]] && q14_ok=1
record "Q14" 4 5 "$q14_ok" "CRD AppRelease exam-release (checkout v3.1.0, replicas=2, canary)"

# Q15 (10 pts, D5): Fixed Service api-svc + Traefik Ingress live check
q15_ok=0
ing_out="$(curl -sS --max-time 4 -H "Host: exam.taskpulse.local" http://127.0.0.1:8080/api 2>/dev/null || true)"
[[ "$ing_out" == *'"app": "taskpulse-api"'* && "$ing_out" == *'"version": "2.0"'* ]] && q15_ok=1
record "Q15" 5 10 "$q15_ok" "Repaired api-svc + Traefik Ingress serving /api on exam.taskpulse.local"

# Q16 (10 pts, D5): Default-deny ingress + allow-api-ingress (live Calico test)
q16_ok=0
np1="$(kubectl -n exam-q16 get netpol default-deny-ingress -o jsonpath='{.metadata.name}' 2>/dev/null || true)"
np2="$(kubectl -n exam-q16 get netpol allow-api-ingress -o jsonpath='{.metadata.name}' 2>/dev/null || true)"
if [[ "$np1" == "default-deny-ingress" && "$np2" == "allow-api-ingress" ]]; then
  allow_out="$(kubectl -n exam-q16 exec allowed-client -- wget -T 3 -qO- http://target-svc/ 2>/dev/null || true)"
  if [[ "$allow_out" == *'"app": "taskpulse-api"'* ]]; then
    if ! kubectl -n exam-q16 exec blocked-client -- wget -T 3 -qO- http://target-svc/ >/dev/null 2>&1; then
      q16_ok=1
    fi
  fi
fi
record "Q16" 5 10 "$q16_ok" "Calico NetworkPolicies allow allowed-client and block blocked-client"

echo ""
echo "----------------------------------------------------------"
printf "  Domain 1 (Design & Build):       %2d / 20\n" "$D1"
printf "  Domain 2 (Deployment):           %2d / 20\n" "$D2"
printf "  Domain 3 (Observability):        %2d / 15\n" "$D3"
printf "  Domain 4 (Env, Config & Sec):    %2d / 25\n" "$D4"
printf "  Domain 5 (Services & Network):   %2d / 20\n" "$D5"
echo "----------------------------------------------------------"
if [[ "$SCORE" -ge 66 ]]; then
  printf "  \033[1;32mFINAL SCORE: %d / %d (%d%%) — PASSED (Pass mark: 66%%)\033[0m\n\n" "$SCORE" "$TOTAL" "$SCORE"
  exit 0
else
  printf "  \033[1;31mFINAL SCORE: %d / %d (%d%%) — NOT YET PASSING (Pass mark: 66%%)\033[0m\n\n" "$SCORE" "$TOTAL" "$SCORE"
  exit 1
fi
