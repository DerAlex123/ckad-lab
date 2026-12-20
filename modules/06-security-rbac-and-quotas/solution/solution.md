# Module 06 — Reference Solution & Annotated Walkthrough

## Task 1 — Namespace Governance (`LimitRange` + `ResourceQuota`)

- **Manifest:** [`task1-governance.yaml`](task1-governance.yaml)
- **`LimitRange` (`default-limits`)** injects `50m`/`64Mi` requests and `200m`/`128Mi` limits into any container that omits them.
- **`ResourceQuota` (`ns-quota`)** caps the entire `ckad-m06` namespace at 10 Pods, `1` CPU / `1Gi` RAM requests, and `2` CPU / `2Gi` RAM limits.

---

## Task 2 — Least-Privilege RBAC

- **Manifest:** [`task2-rbac.yaml`](task2-rbac.yaml)
- **Fastest Exam Imperative Equivalent:**
  ```bash
  kubectl -n ckad-m06 create sa taskpulse-sa
  kubectl -n ckad-m06 create role pod-viewer --verb=get,list,watch --resource=pods
  kubectl -n ckad-m06 create rolebinding taskpulse-sa-viewer \
    --role=pod-viewer --serviceaccount=ckad-m06:taskpulse-sa
  ```
- Verify both allowed and denied actions via `kubectl auth can-i --as=system:serviceaccount:ckad-m06:taskpulse-sa -n ckad-m06`.

---

## Task 3 — Hardened & Scheduled Deployment (`taskpulse-secure`)

- **Manifest:** [`task3-secure-deployment.yaml`](task3-secure-deployment.yaml)
- **Defense-in-Depth Layers:**
  1. `serviceAccountName: taskpulse-sa` — binds the Pod to least-privilege identity.
  2. Pod `securityContext` (`runAsNonRoot: true`, `runAsUser: 1000`, `fsGroup: 1000`) — runs non-root and ensures mounted volumes like `/data` are group-writable by GID 1000.
  3. Container `securityContext` (`allowPrivilegeEscalation: false`, `readOnlyRootFilesystem: true`, `capabilities.drop: ["ALL"]`) — eliminates privilege escalation, strips kernel capabilities, and locks `/` read-only.
  4. `emptyDir` mounted at `/data` — provides the sole writable scratch directory required by TaskPulse's `POST /tasks` endpoint.
  5. `affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution` — strictly schedules onto worker node labeled `tier=backend` (`ckad-lab-worker2`).

---

## Task 4 — Custom Resource (`AppRelease`)

- **Manifest:** [`task4-apprelease.yaml`](task4-apprelease.yaml)
- Discovered via `kubectl api-resources --api-group=taskpulse.io` (`apiVersion: taskpulse.io/v1alpha1`, `kind: AppRelease`, shortname `ar`) and `kubectl explain apprelease.spec`.
