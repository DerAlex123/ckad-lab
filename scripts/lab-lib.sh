#!/usr/bin/env bash
# Shared assertion helpers for CKAD hands-on lab verify.sh scripts.

set -uo pipefail

PASS_COUNT=0
FAIL_COUNT=0

if [[ -t 1 ]]; then
  C_GREEN='\033[0;32m'
  C_RED='\033[0;31m'
  C_YELLOW='\033[1;33m'
  C_CYAN='\033[0;36m'
  C_BOLD='\033[1m'
  C_RESET='\033[0m'
else
  C_GREEN='' C_RED='' C_YELLOW='' C_CYAN='' C_BOLD='' C_RESET=''
fi

lab_header() {
  echo -e "\n${C_BOLD}${C_CYAN}=== $1 ===${C_RESET}\n"
}

pass() {
  PASS_COUNT=$((PASS_COUNT + 1))
  echo -e "  ${C_GREEN}[PASS]${C_RESET} $1"
}

fail() {
  FAIL_COUNT=$((FAIL_COUNT + 1))
  echo -e "  ${C_RED}[FAIL]${C_RESET} $1"
  if [[ -n "${2:-}" ]]; then
    echo -e "         ${C_YELLOW}Hint:${C_RESET} $2"
  fi
}

assert_eq() {
  local desc="$1" actual="$2" expected="$3" hint="${4:-}"
  if [[ "$actual" == "$expected" ]]; then
    pass "$desc"
  else
    fail "$desc (got: '$actual', expected: '$expected')" "$hint"
  fi
}

assert_contains() {
  local desc="$1" haystack="$2" needle="$3" hint="${4:-}"
  if [[ "$haystack" == *"$needle"* ]]; then
    pass "$desc"
  else
    fail "$desc (expected output to contain '$needle')" "$hint"
  fi
}

assert_not_empty() {
  local desc="$1" val="$2" hint="${3:-}"
  if [[ -n "$val" ]]; then
    pass "$desc"
  else
    fail "$desc (value was empty)" "$hint"
  fi
}

assert_cmd() {
  local desc="$1" cmd="$2" hint="${3:-}"
  if eval "$cmd" >/dev/null 2>&1; then
    pass "$desc"
  else
    fail "$desc" "$hint"
  fi
}

assert_pod_ready() {
  local ns="$1" selector_or_name="$2" hint="${3:-Check kubectl describe pod and kubectl logs in namespace $ns}"
  local ready=""
  if [[ "$selector_or_name" == *"="* ]]; then
    ready=$(kubectl -n "$ns" get pods -l "$selector_or_name" -o jsonpath='{.items[0].status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)
    assert_eq "Pod matching '$selector_or_name' in '$ns' is Ready" "$ready" "True" "$hint"
  else
    ready=$(kubectl -n "$ns" get pod "$selector_or_name" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)
    assert_eq "Pod '$selector_or_name' in '$ns' is Ready" "$ready" "True" "$hint"
  fi
}

lab_summary() {
  local total=$((PASS_COUNT + FAIL_COUNT))
  echo ""
  if [[ "$FAIL_COUNT" -eq 0 && "$total" -gt 0 ]]; then
    echo -e "${C_BOLD}${C_GREEN}RESULT: ALL $PASS_COUNT/$total CHECKS PASSED!${C_RESET}\n"
    return 0
  else
    echo -e "${C_BOLD}${C_RED}RESULT: $PASS_COUNT/$total PASSED, $FAIL_COUNT FAILED.${C_RESET}\n"
    return 1
  fi
}
