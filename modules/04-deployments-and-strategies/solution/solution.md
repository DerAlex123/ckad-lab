# Module 04 — Reference Solution & Annotated Walkthrough

## Task 1 — Zero-Downtime Rolling Update & Rollback

- **Manifests:** [`task1-deployment-v1.yaml`](task1-deployment-v1.yaml) → [`task1-deployment-v2.yaml`](task1-deployment-v2.yaml)
- **Key settings:**
  - `strategy.type: RollingUpdate` with `maxSurge: 1` and `maxUnavailable: 0` guarantees Kubernetes brings up 1 new Pod and waits for it to be `Ready` before terminating any old Pod.
  - `kubernetes.io/change-cause` annotation records human-readable notes in `kubectl rollout history`.
- **Exam Speed Workflow:**
  ```bash
  kubectl -n ckad-m04 apply -f solution/task1-deployment-v1.yaml
  kubectl -n ckad-m04 rollout status deploy/taskpulse-api

  # Roll forward imperatively (fast on exam!)
  kubectl -n ckad-m04 set image deploy/taskpulse-api api=taskpulse-api:2.0
  kubectl -n ckad-m04 rollout status deploy/taskpulse-api

  # Practice bad rollout + instant rollback:
  kubectl -n ckad-m04 set image deploy/taskpulse-api api=taskpulse-api:9.9
  kubectl -n ckad-m04 rollout undo deploy/taskpulse-api
  kubectl -n ckad-m04 rollout status deploy/taskpulse-api
  ```

---

## Task 2 — Blue/Green Cutover

- **Manifest:** [`task2-green.yaml`](task2-green.yaml)
- **Why this works:**
  - `taskpulse-blue` (`slot: blue`) continues handling 100% of traffic while `taskpulse-green` (`slot: green`) boots up and becomes `Ready`.
  - Patching `taskpulse-bg-svc` updates `spec.selector.slot` from `blue` to `green` atomically:
    ```bash
    kubectl -n ckad-m04 patch svc taskpulse-bg-svc \
      -p '{"spec":{"selector":{"app":"taskpulse-bg","slot":"green"}}}'
    ```
  - Because `taskpulse-blue` stays deployed, reverting to v1.0 is a single 1-second patch back to `slot: blue`.

---

## Task 3 — 80/20 Canary Release

- **Manifest:** [`task3-canary.yaml`](task3-canary.yaml)
- **Critical Label Design:**
  - `taskpulse-stable` selector & Pod labels: `app: taskpulse-canary, track: stable` (4 replicas)
  - `taskpulse-canary` selector & Pod labels: `app: taskpulse-canary, track: canary` (1 replica)
  - `taskpulse-canary-svc` selector: **`app: taskpulse-canary` ONLY** (omits `track`)
- **Result:** All 5 Ready Pods register in `taskpulse-canary-svc`'s EndpointSlice (`4/5 = 80%` v1.0, `1/5 = 20%` v2.0). Promoting to 100% Canary is just scaling `taskpulse-canary` up to 5 and scaling `taskpulse-stable` down to 0.
