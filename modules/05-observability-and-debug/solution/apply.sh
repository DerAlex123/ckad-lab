#!/usr/bin/env bash
# Idempotently applies the complete reference solution for Module 05.
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NS="ckad-m05"

kubectl get namespace "$NS" >/dev/null 2>&1 || kubectl create namespace "$NS"

echo "==> [Task 1] Deploying taskpulse-probed with startup, readiness, and liveness probes..."
kubectl apply -f "$SCRIPT_DIR/task1-probed-deployment.yaml"
kubectl -n "$NS" rollout status deploy/taskpulse-probed --timeout=120s

echo "==> [Task 2] Fixing all 4 broken Pods (recreating immutable specs cleanly)..."
kubectl -n "$NS" delete pod broken-image broken-crash broken-config broken-oom --ignore-not-found --wait=true
kubectl apply -f "$SCRIPT_DIR/task2-fixed-pods.yaml"
kubectl -n "$NS" wait --for=condition=Ready pod/broken-image pod/broken-crash pod/broken-config pod/broken-oom --timeout=120s

echo "==> [Task 4] Applying migrated batch/v1 CronJob legacy-cleanup..."
kubectl apply -f "$SCRIPT_DIR/task4-legacy-cronjob-v1.yaml"

echo "==> [Task 3] Capturing filtered logs and live metrics..."
kubectl -n "$NS" logs -l app=taskpulse-probed | grep "Starting TaskPulse API" > /tmp/m05-logs.txt

# Metrics Server scrapes kubelets periodically; retry up to 60s for freshly started Pods
echo "    Waiting for Metrics Server to report Pod metrics in '$NS'..."
metrics_ok=0
for _ in $(seq 1 20); do
  if out="$(kubectl top pods -n "$NS" 2>/dev/null)" && echo "$out" | grep -qE '(Mi|Ki)'; then
    printf "%s\n" "$out" > /tmp/m05-top.txt
    metrics_ok=1
    break
  fi
  sleep 3
done

if [[ "$metrics_ok" -ne 1 ]]; then
  echo "WARN: Metrics Server did not return pod metrics within 60s; check metrics-server in kube-system." >&2
  exit 1
fi

echo ""
echo "==> Module 05 solution applied cleanly. Run ../verify.sh to confirm."
