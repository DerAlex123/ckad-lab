# Module 02 — Reference Solution Walkthrough

## 1. ConfigMap (`configmap.yaml`)
Can be created declaratively ([configmap.yaml](configmap.yaml)) or imperatively in seconds:
```bash
kubectl -n ckad-m02 create configmap taskpulse-config \
  --from-literal=APP_ENV=staging \
  --from-literal='message.txt=Hello from CKAD ConfigMap!'
```

## 2. Secret (`secret.yaml`)
Using `stringData:` in YAML lets you write plain text without manually running `base64`—the Kubernetes API server automatically encodes it into `data:` on apply ([secret.yaml](secret.yaml)). Imperative equivalent:
```bash
kubectl -n ckad-m02 create secret generic taskpulse-secret \
  --from-literal=api-token=ckad-super-token-2026
```

## 3. PersistentVolumeClaim (`pvc.yaml`)
Requests `100Mi` with `ReadWriteOnce` using the cluster's default `standard` StorageClass ([pvc.yaml](pvc.yaml)). Because `standard` uses `volumeBindingMode: WaitForFirstConsumer`, the PVC stays `Pending` until `taskpulse-api` mounts it.

## 4. Pod Wiring (`pod.yaml`)
Key design choices in [pod.yaml](pod.yaml):
- **`spec.securityContext.fsGroup: 1000`**: Essential when mounting a dynamically provisioned host-path PVC into a non-root container (`USER 1000`). Kubelet sets group ownership on `/data` to GID `1000` with `setgid` + group-write permissions so `server.py` can write `/data/tasks.json`.
- **`configMapKeyRef` & `secretKeyRef`**: Injects `APP_ENV` and `API_TOKEN` explicitly without leaking unrelated keys into the environment.
- **`volumes[].configMap.items`**: Projects only `message.txt` into `/etc/taskpulse/message.txt` (`readOnly: true`) so `APP_ENV` isn't also written as a stray file in `/etc/taskpulse/`.
- **`persistentVolumeClaim.claimName`**: Attaches `taskpulse-data-pvc` at `/data`, triggering dynamic PV provisioning and transitioning the PVC to `Bound`.

## 5. Verifying Live Persistence
```bash
kubectl -n ckad-m02 exec taskpulse-api -- python3 -c "
import urllib.request, json
req = urllib.request.Request(
    'http://127.0.0.1:8080/tasks',
    data=json.dumps({'title': 'Persist via PVC'}).encode(),
    headers={'Content-Type': 'application/json'},
    method='POST'
)
print(urllib.request.urlopen(req).read().decode())
"
kubectl -n ckad-m02 exec taskpulse-api -- cat /data/tasks.json
```
