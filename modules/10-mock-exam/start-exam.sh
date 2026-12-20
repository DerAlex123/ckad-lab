#!/usr/bin/env bash
# Initializes all 16 namespaces and starter resources for Module 10 Timed CKAD Mock Exam.
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"
MOD_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAB_ROOT="$(cd "$MOD_DIR/../.." && pwd)"

echo "==> Ensuring base TaskPulse images are loaded into kind..."
"$LAB_ROOT/scripts/ensure-images.sh"

echo "==> Ensuring AppRelease CRD is installed..."
kubectl apply -f "$LAB_ROOT/cluster/apprelease-crd.yaml" >/dev/null

echo "==> Copying server.py into starter/q01/ and resetting Q01 artifacts..."
cp "$LAB_ROOT/app/api/server.py" "$MOD_DIR/starter/q01/server.py"
rm -f /tmp/exam-q01-image.tar
docker rmi -f ckad-exam-api:1.0 >/dev/null 2>&1 || true

echo "==> Resetting exam namespaces exam-q01 .. exam-q16..."
for i in $(seq -w 1 16); do
  kubectl delete ns "exam-q${i}" --ignore-not-found --wait=false >/dev/null 2>&1 || true
done
for i in $(seq -w 1 16); do
  while kubectl get ns "exam-q${i}" >/dev/null 2>&1; do sleep 1; done
  kubectl create ns "exam-q${i}" >/dev/null
done

echo "==> Seeding baseline exam scenarios..."

# Q04: Existing Deployment web-api (v1.0, 2 replicas)
kubectl -n exam-q04 apply -f - >/dev/null <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web-api
spec:
  replicas: 2
  selector:
    matchLabels:
      app: web-api
  template:
    metadata:
      labels:
        app: web-api
    spec:
      containers:
        - name: api
          image: taskpulse-api:1.0
          imagePullPolicy: IfNotPresent
          ports:
            - containerPort: 8080
EOF

# Q05: Existing shop-stable (4 replicas) + shop-svc
kubectl -n exam-q05 apply -f - >/dev/null <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: shop-stable
spec:
  replicas: 4
  selector:
    matchLabels:
      app: shop
      track: stable
  template:
    metadata:
      labels:
        app: shop
        track: stable
    spec:
      containers:
        - name: api
          image: taskpulse-api:1.0
          imagePullPolicy: IfNotPresent
          ports:
            - containerPort: 8080
---
apiVersion: v1
kind: Service
metadata:
  name: shop-svc
spec:
  selector:
    app: shop
  ports:
    - port: 80
      targetPort: 8080
EOF

# Q06: Existing Helm release exam-app (v1.0, 1 replica)
helm upgrade --install exam-app "$MOD_DIR/starter/q06-chart" -n exam-q06 --wait >/dev/null

# Q08: Existing Deployment probed-api (no probes yet)
kubectl -n exam-q08 apply -f - >/dev/null <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: probed-api
spec:
  replicas: 1
  selector:
    matchLabels:
      app: probed-api
  template:
    metadata:
      labels:
        app: probed-api
    spec:
      containers:
        - name: api
          image: taskpulse-api:1.0
          imagePullPolicy: IfNotPresent
          ports:
            - containerPort: 8080
EOF

# Q09: Two intentionally broken Pods (broken-cfg, broken-oom)
kubectl -n exam-q09 apply -f - >/dev/null <<'EOF'
apiVersion: v1
kind: Pod
metadata:
  name: broken-cfg
spec:
  containers:
    - name: api
      image: taskpulse-api:1.0
      imagePullPolicy: IfNotPresent
      envFrom:
        - configMapRef:
            name: required-cfg
---
apiVersion: v1
kind: Pod
metadata:
  name: broken-oom
spec:
  containers:
    - name: memhog
      image: python:3.12-alpine
      imagePullPolicy: IfNotPresent
      command: ["python3", "-c", "buf = bytearray(35 * 1024 * 1024); import time; time.sleep(3600)"]
      resources:
        requests:
          memory: 16Mi
        limits:
          memory: 16Mi
EOF

# Q15: Existing web-backend Deployment + broken api-svc (wrong selector & wrong targetPort)
kubectl -n exam-q15 apply -f - >/dev/null <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web-backend
spec:
  replicas: 2
  selector:
    matchLabels:
      app: web
      tier: backend
  template:
    metadata:
      labels:
        app: web
        tier: backend
    spec:
      containers:
        - name: api
          image: taskpulse-api:2.0
          imagePullPolicy: IfNotPresent
          ports:
            - containerPort: 8080
---
apiVersion: v1
kind: Service
metadata:
  name: api-svc
spec:
  selector:
    app: web-wrong
  ports:
    - port: 80
      targetPort: 9090
EOF

# Q16: Target API + Service + allowed-client + blocked-client
kubectl -n exam-q16 apply -f - >/dev/null <<'EOF'
apiVersion: v1
kind: Pod
metadata:
  name: target-api
  labels:
    role: api
spec:
  containers:
    - name: api
      image: taskpulse-api:2.0
      imagePullPolicy: IfNotPresent
      ports:
        - containerPort: 8080
---
apiVersion: v1
kind: Service
metadata:
  name: target-svc
spec:
  selector:
    role: api
  ports:
    - port: 80
      targetPort: 8080
---
apiVersion: v1
kind: Pod
metadata:
  name: allowed-client
  labels:
    access: allowed
spec:
  containers:
    - name: client
      image: busybox:1.36
      imagePullPolicy: IfNotPresent
      command: ["sh", "-c", "sleep 3600"]
---
apiVersion: v1
kind: Pod
metadata:
  name: blocked-client
  labels:
    access: denied
spec:
  containers:
    - name: client
      image: busybox:1.36
      imagePullPolicy: IfNotPresent
      command: ["sh", "-c", "sleep 3600"]
EOF

echo "==> Waiting for baseline pods to settle..."
kubectl -n exam-q04 rollout status deploy/web-api --timeout=90s >/dev/null
kubectl -n exam-q05 rollout status deploy/shop-stable --timeout=90s >/dev/null
kubectl -n exam-q08 rollout status deploy/probed-api --timeout=90s >/dev/null
kubectl -n exam-q15 rollout status deploy/web-backend --timeout=90s >/dev/null
kubectl -n exam-q16 wait --for=condition=Ready pod/target-api pod/allowed-client pod/blocked-client --timeout=90s >/dev/null

echo ""
echo "=========================================================="
echo "  CKAD MOCK EXAM READY! Start your 2-hour timer now."
echo "  Read tasks in: $MOD_DIR/README.md"
echo "  When done run: $MOD_DIR/grade.sh"
echo "=========================================================="
