# Module 05 — Reference Solution & Annotated Walkthrough

## Task 1 — Startup, Readiness & Liveness Probes

- **Manifest:** [`task1-probed-deployment.yaml`](task1-probed-deployment.yaml)
- **Why three separate probes?**
  - **`startupProbe`** (`httpGet /readyz:8080`, `periodSeconds: 2`, `failureThreshold: 15`) gives `taskpulse-api` up to `30s` to finish `STARTUP_DELAY_SEC=3` without `livenessProbe` prematurely restarting it.
  - **`readinessProbe`** (`httpGet /readyz:8080`, `periodSeconds: 3`, `failureThreshold: 2`) gates traffic: calling `/admin/unready` removes the Pod from Service endpoints without restarting it.
  - **`livenessProbe`** (`httpGet /healthz:8080`, `periodSeconds: 5`, `failureThreshold: 3`) detects fatal deadlocks: calling `/admin/fail-health` causes kubelet to restart the container after 3 consecutive `500` responses.

---

## Task 2 — Fixing All 4 Broken Pods

- **Manifest:** [`task2-fixed-pods.yaml`](task2-fixed-pods.yaml)

| Pod | Root Cause Observed | Fastest Exam Fix |
| :--- | :--- | :--- |
| `broken-image` | `ImagePullBackOff` — tag `taskpulse-api:1.0-typo` does not exist. | `kubectl -n ckad-m05 set image pod/broken-image api=taskpulse-api:1.0` |
| `broken-crash` | `CrashLoopBackOff` — `logs -p` shows `can't open file '/app/missing.py'`. | Export YAML, delete `command:` override, `kubectl replace --force -f ...` |
| `broken-config` | `CreateContainerConfigError` — `describe` shows `configmap "missing-cfg" not found`. | `kubectl -n ckad-m05 create cm missing-cfg --from-literal=GREETING_MESSAGE=ok` (auto-recovers!) |
| `broken-oom` | `OOMKilled` (Exit Code `137`) — allocates 40 MiB inside a `16Mi` limit. | Export YAML, raise `limits.memory: 128Mi` (`requests.memory: 64Mi`), `kubectl replace --force -f ...` |

---

## Task 3 — Live Metrics & Filtered Logs

```bash
kubectl top pods -n ckad-m05 > /tmp/m05-top.txt
kubectl -n ckad-m05 logs -l app=taskpulse-probed | grep "Starting TaskPulse API" > /tmp/m05-logs.txt
```

---

## Task 4 — Migrating `batch/v1beta1` CronJob

- **Manifest:** [`task4-legacy-cronjob-v1.yaml`](task4-legacy-cronjob-v1.yaml)
- `kubectl api-resources | grep -i cronjob` shows `batch/v1`. Updating `apiVersion: batch/v1beta1` → `batch/v1` and validating with `kubectl apply --dry-run=server -f ...` upgrades the manifest cleanly.
