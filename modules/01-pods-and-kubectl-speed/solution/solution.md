# Module 01 — Reference Solution Walkthrough

## Task 1: `taskpulse-api` Pod

### Fast Exam Command + Edit
```bash
kubectl -n ckad-m01 run taskpulse-api \
  --image=taskpulse-api:1.0 \
  --port=8080 \
  --labels="app=taskpulse,tier=api,env=dev" \
  --dry-run=client -o yaml > taskpulse-api-pod.yaml
```
Then edit the generated YAML to:
1. Add `metadata.annotations.owner: ckad-student`.
2. Rename `spec.containers[0].name` from `taskpulse-api` to `api`.
3. Add `imagePullPolicy: IfNotPresent` so `kind` uses the locally loaded image.

See [taskpulse-api-pod.yaml](taskpulse-api-pod.yaml) for the final clean manifest.

---

## Task 2: `taskpulse-check` One-Shot Pod

### Fast Exam Command + Edit
```bash
kubectl -n ckad-m01 run taskpulse-check \
  --image=taskpulse-worker:1.0 \
  --restart=Never \
  --dry-run=client -o yaml \
  -- --mode=process --sleep=1 > taskpulse-check-pod.yaml
```
### Why This Works
- `--restart=Never` ensures Kubernetes does not restart the container after it finishes (`exit 0`), letting the Pod enter `status.phase: Succeeded`.
- The bare `--` separator (without `--command`) places `--mode=process` and `--sleep=1` into `spec.containers[0].args`, keeping the image's `ENTRYPOINT ["python3", "/app/worker.py"]` intact.
- Add `imagePullPolicy: IfNotPresent` before applying.

See [taskpulse-check-pod.yaml](taskpulse-check-pod.yaml).

---

## Task 3: Sorted Pod Inventory

```bash
kubectl -n ckad-m01 get pods \
  --sort-by=.metadata.name \
  -o custom-columns=NAME:.metadata.name,STATUS:.status.phase \
  > /tmp/m01-pods.txt
```
Using `-o custom-columns=...` produces clean, deterministic exam output showing `NAME` and `STATUS`, sorted alphabetically by `.metadata.name`.
