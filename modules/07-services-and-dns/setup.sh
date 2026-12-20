#!/usr/bin/env bash
# Module 07 Setup — Seeds ckad-m07 (taskpulse-api + 2 broken Services) and ckad-m07-client (dns-client).
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAB_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

echo "==> [Module 07] Ensuring local TaskPulse images are built and loaded..."
bash "$LAB_ROOT/scripts/ensure-images.sh"

echo "==> [Module 07] Resetting namespaces 'ckad-m07' and 'ckad-m07-client'..."
rm -f /tmp/m07-dns.txt
kubectl delete namespace ckad-m07 ckad-m07-client --ignore-not-found --wait=true >/dev/null
kubectl create namespace ckad-m07 >/dev/null
kubectl create namespace ckad-m07-client >/dev/null

echo "==> [Module 07] Deploying baseline taskpulse-api Deployment (2 replicas) in ckad-m07..."
cat <<'EOF' | kubectl -n ckad-m07 apply -f - >/dev/null
apiVersion: apps/v1
kind: Deployment
metadata:
  name: taskpulse-api
  labels:
    app: taskpulse
    tier: api
spec:
  replicas: 2
  selector:
    matchLabels:
      app: taskpulse
      tier: api
  template:
    metadata:
      labels:
        app: taskpulse
        tier: api
    spec:
      containers:
        - name: api
          image: taskpulse-api:2.0
          imagePullPolicy: IfNotPresent
          ports:
            - name: http
              containerPort: 8080
          env:
            - name: APP_ENV
              value: "m07-services"
          readinessProbe:
            httpGet:
              path: /readyz
              port: 8080
            initialDelaySeconds: 2
            periodSeconds: 3
          livenessProbe:
            httpGet:
              path: /healthz
              port: 8080
            initialDelaySeconds: 5
            periodSeconds: 10
EOF

echo "==> [Module 07] Seeding intentionally broken Services in ckad-m07..."
kubectl -n ckad-m07 apply -f "$SCRIPT_DIR/starter/broken-selector-svc.yaml" >/dev/null
kubectl -n ckad-m07 apply -f "$SCRIPT_DIR/starter/broken-port-svc.yaml" >/dev/null

echo "==> [Module 07] Deploying dns-client Pod in ckad-m07-client..."
cat <<'EOF' | kubectl -n ckad-m07-client apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata:
  name: dns-client
  labels:
    role: client
spec:
  containers:
    - name: client
      image: busybox:1.36
      imagePullPolicy: IfNotPresent
      command: ["sleep", "3600"]
EOF

echo "==> [Module 07] Waiting for baseline workloads to become Ready..."
kubectl -n ckad-m07 rollout status deployment/taskpulse-api --timeout=120s
kubectl -n ckad-m07-client wait --for=condition=Ready pod/dns-client --timeout=120s

echo ""
echo "==> Module 07 environment ready!"
echo "    Namespaces: ckad-m07, ckad-m07-client"
echo "    Read README.md and run ./verify.sh when done."
