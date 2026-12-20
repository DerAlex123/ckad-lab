#!/usr/bin/env bash
# Module 08 Verification — Validates Traefik L7 Ingress + live Calico NetworkPolicy enforcement.
set -uo pipefail

export PATH="$HOME/.local/bin:$PATH"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAB_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$LAB_ROOT/scripts/lab-lib.sh"

NS="ckad-m08"

lab_header "Module 08 Verification — Ingress & Calico NetworkPolicies"

# Baseline checks
assert_pod_ready "$NS" "tester" "Run ./setup.sh to seed ckad-m08."
assert_pod_ready "$NS" "rogue" "Run ./setup.sh to seed ckad-m08."
api_ready=$(kubectl -n "$NS" get deploy api -o jsonpath='{.status.readyReplicas}' 2>/dev/null || echo "0")
assert_eq "Baseline api Deployment has 2 ready replicas" "${api_ready:-0}" "2" "Run ./setup.sh to seed ckad-m08."

# Task 1: Ingress resource & live HTTP checks through Traefik (http://127.0.0.1:8080)
ing_class=$(kubectl -n "$NS" get ingress taskpulse-ingress -o jsonpath='{.spec.ingressClassName}' 2>/dev/null || true)
ing_host=$(kubectl -n "$NS" get ingress taskpulse-ingress -o jsonpath='{.spec.rules[0].host}' 2>/dev/null || true)
assert_eq "Task 1: Ingress taskpulse-ingress uses ingressClassName 'traefik'" "$ing_class" "traefik" "Set spec.ingressClassName: traefik on Ingress taskpulse-ingress."
assert_eq "Task 1: Ingress host is 'taskpulse.local'" "$ing_host" "taskpulse.local" "Set spec.rules[0].host: taskpulse.local."

api_ing_resp=$(curl -sf -m 5 -H "Host: taskpulse.local" http://127.0.0.1:8080/api 2>/dev/null || true)
assert_contains "Task 1: Live Traefik GET /api returns TaskPulse API JSON" \
  "$api_ing_resp" '"app": "taskpulse-api"' \
  "Check Ingress /api -> api-svc:80 AND allow-to-api permits Ingress from namespace traefik on TCP 8080."

fe_ing_resp=$(curl -sf -m 5 -H "Host: taskpulse.local" http://127.0.0.1:8080/ 2>/dev/null || true)
assert_contains "Task 1: Live Traefik GET / returns nginx frontend HTML" \
  "$fe_ing_resp" "nginx" \
  "Check Ingress / -> frontend-svc:80 AND allow-ingress-to-frontend permits Ingress from namespace traefik on TCP 80."

# Task 2: default-deny-all
dd_types=$(kubectl -n "$NS" get netpol default-deny-all -o json 2>/dev/null | jq -r '(.spec.policyTypes // []) | sort | join(",")' 2>/dev/null || true)
dd_sel=$(kubectl -n "$NS" get netpol default-deny-all -o json 2>/dev/null | jq -c '.spec.podSelector' 2>/dev/null || true)
dd_rules=$(kubectl -n "$NS" get netpol default-deny-all -o json 2>/dev/null | jq -r '((.spec.ingress // []) | length) + ((.spec.egress // []) | length)' 2>/dev/null || echo "-1")
assert_eq "Task 2: default-deny-all isolates both Egress and Ingress" "$dd_types" "Egress,Ingress" "Create default-deny-all with policyTypes: [Ingress, Egress]."
assert_eq "Task 2: default-deny-all selects all pods ({})" "$dd_sel" "{}" "Use podSelector: {} on default-deny-all."
assert_eq "Task 2: default-deny-all has no allow rules" "$dd_rules" "0" "Omit ingress and egress allow rules in default-deny-all."

# Task 3: allow-dns-egress
dns_types=$(kubectl -n "$NS" get netpol allow-dns-egress -o json 2>/dev/null | jq -r '(.spec.policyTypes // []) | join(",")' 2>/dev/null || true)
dns_ports=$(kubectl -n "$NS" get netpol allow-dns-egress -o json 2>/dev/null | jq -r '[.spec.egress[]?.ports[]? | "\(.protocol // "TCP"):\(.port)"] | sort | unique | join(",")' 2>/dev/null || true)
assert_contains "Task 3: allow-dns-egress has policyType Egress" "$dns_types" "Egress" "Create NetworkPolicy allow-dns-egress with policyTypes: [Egress]."
assert_contains "Task 3: allow-dns-egress allows UDP:53" "$dns_ports" "UDP:53" "Allow UDP port 53 to kube-system in allow-dns-egress."
assert_contains "Task 3: allow-dns-egress allows TCP:53" "$dns_ports" "TCP:53" "Allow TCP port 53 to kube-system in allow-dns-egress."

# Task 4: Zero-trust tier NetworkPolicies
api_np_role=$(kubectl -n "$NS" get netpol allow-to-api -o jsonpath='{.spec.podSelector.matchLabels.role}' 2>/dev/null || true)
api_np_types=$(kubectl -n "$NS" get netpol allow-to-api -o jsonpath='{.spec.policyTypes[*]}' 2>/dev/null || true)
assert_eq "Task 4a: allow-to-api selects role=api" "$api_np_role" "api" "Set podSelector.matchLabels.role: api on allow-to-api."
assert_contains "Task 4a: allow-to-api has policyType Ingress" "$api_np_types" "Ingress" "Set policyTypes: [Ingress] on allow-to-api."

fe_eg_role=$(kubectl -n "$NS" get netpol allow-frontend-egress -o jsonpath='{.spec.podSelector.matchLabels.role}' 2>/dev/null || true)
fe_eg_types=$(kubectl -n "$NS" get netpol allow-frontend-egress -o jsonpath='{.spec.policyTypes[*]}' 2>/dev/null || true)
assert_eq "Task 4b: allow-frontend-egress selects role=frontend" "$fe_eg_role" "frontend" "Set podSelector.matchLabels.role: frontend on allow-frontend-egress."
assert_contains "Task 4b: allow-frontend-egress has policyType Egress" "$fe_eg_types" "Egress" "Set policyTypes: [Egress] on allow-frontend-egress."

fe_in_role=$(kubectl -n "$NS" get netpol allow-ingress-to-frontend -o jsonpath='{.spec.podSelector.matchLabels.role}' 2>/dev/null || true)
fe_in_types=$(kubectl -n "$NS" get netpol allow-ingress-to-frontend -o jsonpath='{.spec.policyTypes[*]}' 2>/dev/null || true)
assert_eq "Task 4c: allow-ingress-to-frontend selects role=frontend" "$fe_in_role" "frontend" "Set podSelector.matchLabels.role: frontend on allow-ingress-to-frontend."
assert_contains "Task 4c: allow-ingress-to-frontend has policyType Ingress" "$fe_in_types" "Ingress" "Set policyTypes: [Ingress] on allow-ingress-to-frontend."

# LIVE CALICO ENFORCEMENT TESTS
tester_resp=$(kubectl -n "$NS" exec tester -- wget -T 3 -qO- http://api-svc.ckad-m08.svc.cluster.local/ 2>/dev/null || true)
assert_contains "LIVE CALICO: tester (role=frontend) CAN reach api-svc" \
  "$tester_resp" '"app": "taskpulse-api"' \
  "Check allow-dns-egress, allow-frontend-egress (TCP 8080 -> role=api), and allow-to-api (OR syntax for role=frontend vs traefik ns!)."

if kubectl -n "$NS" exec rogue -- wget -T 3 -qO- http://api-svc.ckad-m08.svc.cluster.local/ >/dev/null 2>&1; then
  fail "LIVE CALICO: rogue (role=rogue) MUST be blocked from reaching api-svc" \
    "rogue reached api-svc! Verify default-deny-all selects {} with Ingress+Egress and allow-to-api only allows role=frontend or namespace traefik."
else
  pass "LIVE CALICO: rogue (role=rogue) is BLOCKED from reaching api-svc"
fi

lab_summary
