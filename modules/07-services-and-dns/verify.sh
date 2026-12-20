#!/usr/bin/env bash
# Module 07 Verification — Validates Services, EndpointSlices, CoreDNS, and live HTTP routing.
set -uo pipefail

export PATH="$HOME/.local/bin:$PATH"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAB_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$LAB_ROOT/scripts/lab-lib.sh"

NS="ckad-m07"
CLIENT_NS="ckad-m07-client"

ready_endpoint_count() {
  local svc="$1"
  kubectl -n "$NS" get endpointslices -l "kubernetes.io/service-name=${svc}" -o json 2>/dev/null \
    | jq -r '[.items[]?.endpoints[]? | select(.conditions.ready == true) | .addresses[]] | length' 2>/dev/null || echo "0"
}

client_get() {
  local url="$1"
  kubectl -n "$CLIENT_NS" exec dns-client -- wget -T 3 -qO- "$url" 2>/dev/null || true
}

lab_header "Module 07 Verification — Services & CoreDNS"

# Baseline checks
api_ready=$(kubectl -n "$NS" get deploy taskpulse-api -o jsonpath='{.status.readyReplicas}' 2>/dev/null || echo "0")
assert_eq "Baseline taskpulse-api has 2 ready replicas" "${api_ready:-0}" "2" "Run ./setup.sh to seed the baseline Deployment."
assert_pod_ready "$CLIENT_NS" "dns-client" "Run ./setup.sh to create dns-client in $CLIENT_NS."

# Task 1: ClusterIP Service taskpulse-api-svc
svc1_type=$(kubectl -n "$NS" get svc taskpulse-api-svc -o jsonpath='{.spec.type}' 2>/dev/null || true)
svc1_cip=$(kubectl -n "$NS" get svc taskpulse-api-svc -o jsonpath='{.spec.clusterIP}' 2>/dev/null || true)
svc1_port=$(kubectl -n "$NS" get svc taskpulse-api-svc -o jsonpath='{.spec.ports[0].port}' 2>/dev/null || true)
svc1_tport=$(kubectl -n "$NS" get svc taskpulse-api-svc -o jsonpath='{.spec.ports[0].targetPort}' 2>/dev/null || true)
svc1_eps=$(ready_endpoint_count "taskpulse-api-svc")

assert_eq "Task 1: taskpulse-api-svc type is ClusterIP" "$svc1_type" "ClusterIP" "Create ClusterIP Service taskpulse-api-svc in $NS."
if [[ -n "$svc1_cip" && "$svc1_cip" != "None" ]]; then
  pass "Task 1: taskpulse-api-svc has a ClusterIP ($svc1_cip)"
else
  fail "Task 1: taskpulse-api-svc must have a non-empty ClusterIP (got: '$svc1_cip')" "Do not set clusterIP: None on taskpulse-api-svc."
fi
assert_eq "Task 1: taskpulse-api-svc port is 80" "$svc1_port" "80" "Set spec.ports[0].port to 80."
if [[ "$svc1_tport" == "8080" || "$svc1_tport" == "http" ]]; then
  pass "Task 1: taskpulse-api-svc targetPort routes to 8080 ($svc1_tport)"
else
  fail "Task 1: taskpulse-api-svc targetPort should be 8080 (got: '$svc1_tport')" "Set spec.ports[0].targetPort to 8080."
fi
if [[ "${svc1_eps:-0}" -ge 2 ]]; then
  pass "Task 1: taskpulse-api-svc has >=2 ready endpoints ($svc1_eps)"
else
  fail "Task 1: taskpulse-api-svc has $svc1_eps ready endpoints (expected >=2)" "Check selector matches app=taskpulse,tier=api."
fi
svc1_resp=$(client_get "http://taskpulse-api-svc.${NS}.svc.cluster.local/")
assert_contains "Task 1: Live HTTP via taskpulse-api-svc succeeds from dns-client" "$svc1_resp" '"app": "taskpulse-api"' "Verify selector and port/targetPort on taskpulse-api-svc."

# Task 2: NodePort Service taskpulse-nodeport
svc2_type=$(kubectl -n "$NS" get svc taskpulse-nodeport -o jsonpath='{.spec.type}' 2>/dev/null || true)
svc2_port=$(kubectl -n "$NS" get svc taskpulse-nodeport -o jsonpath='{.spec.ports[0].port}' 2>/dev/null || true)
svc2_tport=$(kubectl -n "$NS" get svc taskpulse-nodeport -o jsonpath='{.spec.ports[0].targetPort}' 2>/dev/null || true)
svc2_nport=$(kubectl -n "$NS" get svc taskpulse-nodeport -o jsonpath='{.spec.ports[0].nodePort}' 2>/dev/null || true)
svc2_eps=$(ready_endpoint_count "taskpulse-nodeport")

assert_eq "Task 2: taskpulse-nodeport type is NodePort" "$svc2_type" "NodePort" "Create NodePort Service taskpulse-nodeport in $NS."
assert_eq "Task 2: taskpulse-nodeport port is 80" "$svc2_port" "80" "Set spec.ports[0].port to 80."
if [[ "$svc2_tport" == "8080" || "$svc2_tport" == "http" ]]; then
  pass "Task 2: taskpulse-nodeport targetPort routes to 8080 ($svc2_tport)"
else
  fail "Task 2: taskpulse-nodeport targetPort should be 8080 (got: '$svc2_tport')" "Set spec.ports[0].targetPort to 8080."
fi
assert_eq "Task 2: taskpulse-nodeport nodePort is 30090" "$svc2_nport" "30090" "Set spec.ports[0].nodePort to 30090."
if [[ "${svc2_eps:-0}" -ge 2 ]]; then
  pass "Task 2: taskpulse-nodeport has >=2 ready endpoints ($svc2_eps)"
else
  fail "Task 2: taskpulse-nodeport has $svc2_eps ready endpoints (expected >=2)" "Check selector matches app=taskpulse,tier=api."
fi
svc2_resp=$(client_get "http://taskpulse-nodeport.${NS}.svc.cluster.local/")
assert_contains "Task 2: Live HTTP via taskpulse-nodeport succeeds from dns-client" "$svc2_resp" '"app": "taskpulse-api"' "Verify selector and port mapping on taskpulse-nodeport."

# Task 3: Headless Service taskpulse-headless
svc3_cip=$(kubectl -n "$NS" get svc taskpulse-headless -o jsonpath='{.spec.clusterIP}' 2>/dev/null || true)
svc3_port=$(kubectl -n "$NS" get svc taskpulse-headless -o jsonpath='{.spec.ports[0].port}' 2>/dev/null || true)
svc3_eps=$(ready_endpoint_count "taskpulse-headless")

assert_eq "Task 3: taskpulse-headless has clusterIP: None" "$svc3_cip" "None" "Create taskpulse-headless with spec.clusterIP: None."
assert_eq "Task 3: taskpulse-headless port is 8080" "$svc3_port" "8080" "Expose port 8080 on taskpulse-headless."
if [[ "${svc3_eps:-0}" -ge 2 ]]; then
  pass "Task 3: taskpulse-headless has >=2 ready endpoints ($svc3_eps)"
else
  fail "Task 3: taskpulse-headless has $svc3_eps ready endpoints (expected >=2)" "Check selector matches app=taskpulse,tier=api."
fi
svc3_resp=$(client_get "http://taskpulse-headless.${NS}.svc.cluster.local:8080/")
assert_contains "Task 3: Live HTTP via taskpulse-headless:8080 succeeds from dns-client" "$svc3_resp" '"app": "taskpulse-api"' "Verify DNS resolution and port 8080 on taskpulse-headless."

# Task 4: Troubleshoot & fix broken-selector-svc and broken-port-svc
b1_eps=$(ready_endpoint_count "broken-selector-svc")
if [[ "${b1_eps:-0}" -ge 2 ]]; then
  pass "Task 4a: broken-selector-svc has >=2 ready endpoints ($b1_eps)"
else
  fail "Task 4a: broken-selector-svc has $b1_eps ready endpoints (expected >=2)" "Fix selector on broken-selector-svc to match app=taskpulse,tier=api."
fi
b1_resp=$(client_get "http://broken-selector-svc.${NS}.svc.cluster.local/")
assert_contains "Task 4a: Live HTTP via broken-selector-svc succeeds from dns-client" "$b1_resp" '"app": "taskpulse-api"' "Inspect kubectl -n $NS describe svc broken-selector-svc."

b2_eps=$(ready_endpoint_count "broken-port-svc")
if [[ "${b2_eps:-0}" -ge 2 ]]; then
  pass "Task 4b: broken-port-svc has >=2 ready endpoints ($b2_eps)"
else
  fail "Task 4b: broken-port-svc has $b2_eps ready endpoints (expected >=2)" "Ensure selector on broken-port-svc matches app=taskpulse,tier=api."
fi
b2_resp=$(client_get "http://broken-port-svc.${NS}.svc.cluster.local/")
assert_contains "Task 4b: Live HTTP via broken-port-svc succeeds from dns-client" "$b2_resp" '"app": "taskpulse-api"' "Fix targetPort on broken-port-svc from 9090 to 8080."

# Task 5: Cross-namespace CoreDNS output saved to /tmp/m07-dns.txt
if [[ -s /tmp/m07-dns.txt ]]; then
  pass "Task 5: /tmp/m07-dns.txt exists and is non-empty"
  dns_content=$(cat /tmp/m07-dns.txt)
  assert_contains "Task 5: /tmp/m07-dns.txt contains FQDN taskpulse-api-svc.ckad-m07.svc.cluster.local" \
    "$dns_content" "taskpulse-api-svc.ckad-m07.svc.cluster.local" \
    "Run nslookup taskpulse-api-svc.ckad-m07.svc.cluster.local from dns-client and save output to /tmp/m07-dns.txt."
  assert_contains "Task 5: /tmp/m07-dns.txt contains live HTTP response from taskpulse-api" \
    "$dns_content" "taskpulse-api" \
    "Also append the wget HTTP JSON response from http://taskpulse-api-svc.ckad-m07.svc.cluster.local/ to /tmp/m07-dns.txt."
else
  fail "Task 5: /tmp/m07-dns.txt is missing or empty" "Write cross-namespace nslookup + HTTP response from dns-client to /tmp/m07-dns.txt."
fi

lab_summary
