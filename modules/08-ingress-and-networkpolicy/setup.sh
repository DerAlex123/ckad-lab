#!/usr/bin/env bash
# Module 08 Setup — Seeds ckad-m08 with frontend, api, tester (role=frontend), and rogue (role=rogue).
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAB_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

echo "==> [Module 08] Ensuring local TaskPulse images are built and loaded..."
bash "$LAB_ROOT/scripts/ensure-images.sh"

echo "==> [Module 08] Resetting namespace 'ckad-m08'..."
kubectl delete namespace ckad-m08 --ignore-not-found --wait=true >/dev/null
kubectl create namespace ckad-m08 >/dev/null

# Ensure namespace traefik is labeled (K8s also auto-sets kubernetes.io/metadata.name=traefik)
if kubectl get namespace traefik >/dev/null 2>&1; then
  kubectl label namespace traefik app.kubernetes.io/name=traefik --overwrite >/dev/null 2>&1 || true
fi

echo "==> [Module 08] Deploying frontend, api, tester, and rogue workloads in ckad-m08..."
cat <<'EOF' | kubectl -n ckad-m08 apply -f - >/dev/null
apiVersion: apps/v1
kind: Deployment
metadata:
  name: frontend
  labels:
    role: frontend
spec:
  replicas: 1
  selector:
    matchLabels:
      role: frontend
      app: frontend
  template:
    metadata:
      labels:
        role: frontend
        app: frontend
    spec:
      containers:
        - name: nginx
          image: nginx:1.27-alpine
          imagePullPolicy: IfNotPresent
          ports:
            - name: http
              containerPort: 80
---
apiVersion: v1
kind: Service
metadata:
  name: frontend-svc
spec:
  type: ClusterIP
  selector:
    role: frontend
    app: frontend
  ports:
    - name: http
      protocol: TCP
      port: 80
      targetPort: 80
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: api
  labels:
    role: api
spec:
  replicas: 2
  selector:
    matchLabels:
      role: api
      app: taskpulse-api
  template:
    metadata:
      labels:
        role: api
        app: taskpulse-api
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
              value: "m08-zero-trust"
          readinessProbe:
            httpGet:
              path: /readyz
              port: 8080
            initialDelaySeconds: 2
            periodSeconds: 3
---
apiVersion: v1
kind: Service
metadata:
  name: api-svc
spec:
  type: ClusterIP
  selector:
    role: api
    app: taskpulse-api
  ports:
    - name: http
      protocol: TCP
      port: 80
      targetPort: 8080
---
apiVersion: v1
kind: Pod
metadata:
  name: tester
  labels:
    role: frontend
spec:
  containers:
    - name: tester
      image: busybox:1.36
      imagePullPolicy: IfNotPresent
      command: ["sleep", "3600"]
---
apiVersion: v1
kind: Pod
metadata:
  name: rogue
  labels:
    role: rogue
spec:
  containers:
    - name: rogue
      image: busybox:1.36
      imagePullPolicy: IfNotPresent
      command: ["sleep", "3600"]
EOF

echo "==> [Module 08] Waiting for baseline workloads to become Ready..."
kubectl -n ckad-m08 rollout status deployment/frontend --timeout=120s
kubectl -n ckad-m08 rollout status deployment/api --timeout=120s
kubectl -n ckad-m08 wait --for=condition=Ready pod/tester pod/rogue --timeout=120s

echo ""
echo "==> Module 08 environment ready!"
echo "    Namespace: ckad-m08 (frontend, api, tester[role=frontend], rogue[role=rogue])"
echo "    Traefik Ingress entrypoint: http://127.0.0.1:8080"
echo "    Read README.md and run ./verify.sh when done."
