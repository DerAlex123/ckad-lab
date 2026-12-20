# Module 03 — Reference Solution Walkthrough

## Task 1: Multi-Container Pod (`pod-stack.yaml`)

Our reference [pod-stack.yaml](pod-stack.yaml) demonstrates the modern **Kubernetes Native Sidecar** pattern:
- **`spec.securityContext` (`runAsUser: 1000`, `runAsGroup: 1000`, `fsGroup: 1000`)**: Guarantees that `busybox:1.36` (`log-shipper`) does not create `/var/log/taskpulse/api.log` as `root:root` (`0644`), which would otherwise cause `PermissionError` when `api` (UID 1000) tries to append logs.
- **`seed-data` in `initContainers`** (no `restartPolicy`): Runs first, writes `/data/tasks.json` (2 tasks), and exits `0`.
- **`log-shipper` in `initContainers` with `restartPolicy: Always`**: Starts *after* `seed-data` completes and *before* `api` starts, ensuring `/var/log/taskpulse/api.log` exists and is tailed from the very first log line of `api`.

### Classic Sidecar Alternative
If you prefer the classic sidecar style, simply remove `restartPolicy: Always` and move `log-shipper` into `spec.containers:` alongside `api`. Both approaches work identically for long-running Pods and are accepted by `verify.sh`.

---

## Task 2: DaemonSet (`daemonset.yaml`)
See [daemonset.yaml](daemonset.yaml). Because `ckad-lab-control-plane` carries the `NoSchedule` taint, the DaemonSet automatically schedules 1 Pod on `ckad-lab-worker` and 1 Pod on `ckad-lab-worker2` (`numberReady: 2`).

---

## Task 3: Parallel Job (`job.yaml`)
Scaffolded with:
```bash
kubectl -n ckad-m03 create job taskpulse-batch \
  --image=taskpulse-worker:1.0 \
  --dry-run=client -o yaml \
  -- --mode=process --sleep=1 > job.yaml
```
Then edited to add `completions: 4`, `parallelism: 2`, `backoffLimit: 3`, and `imagePullPolicy: IfNotPresent` ([job.yaml](job.yaml)).

---

## Task 4: CronJob (`cronjob.yaml`)
Scaffolded with:
```bash
kubectl -n ckad-m03 create cronjob taskpulse-reporter \
  --image=taskpulse-worker:1.0 \
  --schedule="*/5 * * * *" \
  --dry-run=client -o yaml \
  -- --mode=report > cronjob.yaml
```
Then edited to add `successfulJobsHistoryLimit: 2`, `failedJobsHistoryLimit: 1`, `concurrencyPolicy: Forbid`, and `imagePullPolicy: IfNotPresent` ([cronjob.yaml](cronjob.yaml)).

To trigger a one-off test run immediately without waiting 5 minutes:
```bash
kubectl -n ckad-m03 create job test-report --from=cronjob/taskpulse-reporter
kubectl -n ckad-m03 logs job/test-report
kubectl -n ckad-m03 delete job test-report
```
