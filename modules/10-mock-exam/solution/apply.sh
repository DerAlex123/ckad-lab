#!/usr/bin/env bash
# Reference solution applier for Module 10 Timed CKAD Mock Exam (all 16 questions).
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"
MOD_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LAB_ROOT="$(cd "$MOD_DIR/../.." && pwd)"

# Q01: Build custom image, export tar, load into kind, deploy Pod
cp "$LAB_ROOT/app/api/server.py" "$MOD_DIR/starter/q01/server.py"
cat > "$MOD_DIR/solution/Dockerfile.q01" <<'EOF'
FROM python:3.12-alpine
WORKDIR /app
COPY server.py /app/server.py
ENV APP_VERSION=exam-1.0
RUN mkdir -p /data && chown 1000:1000 /data
USER 1000
EXPOSE 8080
ENTRYPOINT ["python3", "/app/server.py"]
EOF
docker build -q -t ckad-exam-api:1.0 -f "$MOD_DIR/solution/Dockerfile.q01" "$MOD_DIR/starter/q01" >/dev/null
docker save -o /tmp/exam-q01-image.tar ckad-exam-api:1.0
kind load docker-image ckad-exam-api:1.0 --name ckad-lab >/dev/null 2>&1
kubectl -n exam-q01 apply -f - >/dev/null <<'EOF'
apiVersion: v1
kind: Pod
metadata:
  name: exam-api
spec:
  containers:
    - name: api
      image: ckad-exam-api:1.0
      imagePullPolicy: IfNotPresent
      ports:
        - containerPort: 8080
EOF

# Q02: PVC + Init + API + Sidecar
kubectl -n exam-q02 apply -f - >/dev/null <<'EOF'
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: exam-data-pvc
spec:
  accessModes: ["ReadWriteOnce"]
  resources:
    requests:
      storage: 100Mi
---
apiVersion: v1
kind: Pod
metadata:
  name: pulse-combo
spec:
  securityContext:
    fsGroup: 1000
  volumes:
    - name: data
      persistentVolumeClaim:
        claimName: exam-data-pvc
    - name: logs
      emptyDir: {}
  initContainers:
    - name: seeder
      image: taskpulse-worker:1.0
      imagePullPolicy: IfNotPresent
      args: ["--mode=seed", "--data-dir=/data"]
      volumeMounts:
        - name: data
          mountPath: /data
  containers:
    - name: api
      image: taskpulse-api:1.0
      imagePullPolicy: IfNotPresent
      env:
        - name: DATA_DIR
          value: /data
        - name: LOG_FILE
          value: /var/log/pulse/app.log
      volumeMounts:
        - name: data
          mountPath: /data
        - name: logs
          mountPath: /var/log/pulse
    - name: streamer
      image: busybox:1.36
      imagePullPolicy: IfNotPresent
      command: ["sh", "-c", "touch /var/log/pulse/app.log && tail -f /var/log/pulse/app.log"]
      volumeMounts:
        - name: logs
          mountPath: /var/log/pulse
EOF

# Q03: CronJob + manual Job
kubectl -n exam-q03 apply -f - >/dev/null <<'EOF'
apiVersion: batch/v1
kind: CronJob
metadata:
  name: nightly-report
spec:
  schedule: "*/10 * * * *"
  successfulJobsHistoryLimit: 2
  failedJobsHistoryLimit: 1
  concurrencyPolicy: Forbid
  jobTemplate:
    spec:
      template:
        spec:
          restartPolicy: OnFailure
          containers:
            - name: worker
              image: taskpulse-worker:1.0
              imagePullPolicy: IfNotPresent
              args: ["--mode=report"]
EOF
kubectl -n exam-q03 delete job nightly-report-manual --ignore-not-found >/dev/null
kubectl -n exam-q03 create job --from=cronjob/nightly-report nightly-report-manual >/dev/null

# Q04: Rolling Update web-api
kubectl -n exam-q04 patch deploy web-api --type=strategic -p '{
  "spec": {
    "replicas": 3,
    "strategy": {
      "type": "RollingUpdate",
      "rollingUpdate": {"maxSurge": 1, "maxUnavailable": 0}
    }
  }
}' >/dev/null
kubectl -n exam-q04 set image deploy/web-api api=taskpulse-api:2.0 >/dev/null

# Q05: Canary Deployment
kubectl -n exam-q05 apply -f - >/dev/null <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: shop-canary
spec:
  replicas: 1
  selector:
    matchLabels:
      app: shop
      track: canary
  template:
    metadata:
      labels:
        app: shop
        track: canary
    spec:
      containers:
        - name: api
          image: taskpulse-api:2.0
          imagePullPolicy: IfNotPresent
          ports:
            - containerPort: 8080
EOF

# Q06: Helm upgrade
helm upgrade exam-app "$MOD_DIR/starter/q06-chart" -n exam-q06 \
  --set image.tag=2.0 --set replicaCount=2 --wait >/dev/null

# Q07: Kustomize prod overlay
mkdir -p "$MOD_DIR/solution/q07-overlay"
cat > "$MOD_DIR/solution/q07-overlay/kustomization.yaml" <<'EOF'
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: exam-q07
namePrefix: prod-
resources:
  - ../../starter/q07-kustomize/base
replicas:
  - name: taskpulse-api
    count: 2
images:
  - name: taskpulse-api
    newTag: "2.0"
EOF
kubectl apply -k "$MOD_DIR/solution/q07-overlay" >/dev/null

# Q08: Add probes to probed-api
kubectl -n exam-q08 patch deploy probed-api --type=strategic -p '{
  "spec": {
    "template": {
      "spec": {
        "containers": [{
          "name": "api",
          "readinessProbe": {"httpGet": {"path": "/readyz", "port": 8080}, "periodSeconds": 5},
          "livenessProbe": {"httpGet": {"path": "/healthz", "port": 8080}, "initialDelaySeconds": 5, "periodSeconds": 10}
        }]
      }
    }
  }
}' >/dev/null

# Q09: Fix broken-cfg (create missing ConfigMap) and broken-oom (recreate with 128Mi limit)
kubectl -n exam-q09 create configmap required-cfg --from-literal=APP_ENV=fixed --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl -n exam-q09 delete pod broken-cfg broken-oom --force --grace-period=0 >/dev/null 2>&1 || true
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
          memory: 64Mi
        limits:
          memory: 128Mi
EOF

# Q10: Migrate deprecated batch/v1beta1 CronJob to batch/v1
sed 's|batch/v1beta1|batch/v1|' "$MOD_DIR/starter/q10-legacy-cronjob.yaml" | kubectl apply -f - >/dev/null

# Q11: ConfigMap + Secret consumed by cfg-api
kubectl -n exam-q11 create configmap app-cfg \
  --from-literal=APP_ENV=prod \
  --from-literal="message.txt=CKAD Exam Live" \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl -n exam-q11 create secret generic app-sec \
  --from-literal=api-token=exam-secret-99 \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl -n exam-q11 apply -f - >/dev/null <<'EOF'
apiVersion: v1
kind: Pod
metadata:
  name: cfg-api
spec:
  volumes:
    - name: cfg-vol
      configMap:
        name: app-cfg
  containers:
    - name: api
      image: taskpulse-api:1.0
      imagePullPolicy: IfNotPresent
      env:
        - name: APP_ENV
          valueFrom:
            configMapKeyRef:
              name: app-cfg
              key: APP_ENV
        - name: API_TOKEN
          valueFrom:
            secretKeyRef:
              name: app-sec
              key: api-token
      volumeMounts:
        - name: cfg-vol
          mountPath: /etc/taskpulse
EOF

# Q12: ServiceAccount + Role + RoleBinding + Pod
kubectl -n exam-q12 create sa monitor-sa --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl -n exam-q12 create role pod-list-role --verb=get,list --resource=pods --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl -n exam-q12 create rolebinding monitor-binding --role=pod-list-role --serviceaccount=exam-q12:monitor-sa --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl -n exam-q12 apply -f - >/dev/null <<'EOF'
apiVersion: v1
kind: Pod
metadata:
  name: monitor-pod
spec:
  serviceAccountName: monitor-sa
  containers:
    - name: client
      image: busybox:1.36
      imagePullPolicy: IfNotPresent
      command: ["sh", "-c", "sleep 3600"]
EOF

# Q13: ResourceQuota + hardened SecurityContext Pod
kubectl -n exam-q13 apply -f - >/dev/null <<'EOF'
apiVersion: v1
kind: ResourceQuota
metadata:
  name: exam-quota
spec:
  hard:
    pods: "5"
    requests.cpu: "500m"
    limits.memory: "512Mi"
---
apiVersion: v1
kind: Pod
metadata:
  name: hardened-api
spec:
  securityContext:
    runAsNonRoot: true
    runAsUser: 1000
  volumes:
    - name: data
      emptyDir: {}
  containers:
    - name: api
      image: taskpulse-api:2.0
      imagePullPolicy: IfNotPresent
      securityContext:
        allowPrivilegeEscalation: false
        readOnlyRootFilesystem: true
        capabilities:
          drop: ["ALL"]
      resources:
        requests:
          cpu: 50m
          memory: 64Mi
        limits:
          cpu: 200m
          memory: 128Mi
      volumeMounts:
        - name: data
          mountPath: /data
EOF

# Q14: CRD AppRelease
kubectl -n exam-q14 apply -f - >/dev/null <<'EOF'
apiVersion: taskpulse.io/v1alpha1
kind: AppRelease
metadata:
  name: exam-release
spec:
  appName: checkout
  version: "3.1.0"
  replicas: 2
  channel: canary
EOF

# Q15: Fix api-svc + Traefik Ingress
kubectl -n exam-q15 apply -f - >/dev/null <<'EOF'
apiVersion: v1
kind: Service
metadata:
  name: api-svc
spec:
  selector:
    app: web
    tier: backend
  ports:
    - port: 80
      targetPort: 8080
---
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: exam-ingress
spec:
  ingressClassName: traefik
  rules:
    - host: exam.taskpulse.local
      http:
        paths:
          - path: /api
            pathType: Prefix
            backend:
              service:
                name: api-svc
                port:
                  number: 80
EOF

# Q16: Default-deny + allow-api-ingress NetworkPolicies
kubectl -n exam-q16 apply -f - >/dev/null <<'EOF'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny-ingress
spec:
  podSelector: {}
  policyTypes:
    - Ingress
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-api-ingress
spec:
  podSelector:
    matchLabels:
      role: api
  policyTypes:
    - Ingress
  ingress:
    - from:
        - podSelector:
            matchLabels:
              access: allowed
      ports:
        - protocol: TCP
          port: 8080
EOF

echo "==> Waiting for all 16 exam solutions to become Ready..."
kubectl -n exam-q01 wait --for=condition=Ready pod/exam-api --timeout=90s >/dev/null
kubectl -n exam-q02 wait --for=condition=Ready pod/pulse-combo --timeout=90s >/dev/null
kubectl -n exam-q03 wait --for=condition=Complete job/nightly-report-manual --timeout=90s >/dev/null
kubectl -n exam-q04 rollout status deploy/web-api --timeout=90s >/dev/null
kubectl -n exam-q05 rollout status deploy/shop-canary --timeout=90s >/dev/null
kubectl -n exam-q07 rollout status deploy/prod-taskpulse-api --timeout=90s >/dev/null
kubectl -n exam-q08 rollout status deploy/probed-api --timeout=90s >/dev/null
kubectl -n exam-q09 wait --for=condition=Ready pod/broken-cfg pod/broken-oom --timeout=90s >/dev/null
kubectl -n exam-q11 wait --for=condition=Ready pod/cfg-api --timeout=90s >/dev/null
kubectl -n exam-q12 wait --for=condition=Ready pod/monitor-pod --timeout=90s >/dev/null
kubectl -n exam-q13 wait --for=condition=Ready pod/hardened-api --timeout=90s >/dev/null
sleep 3
echo "==> All 16 reference solutions applied."
