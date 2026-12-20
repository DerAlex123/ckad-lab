# API Deprecations — Why Old YAML Suddenly Stops Working

Imagine pulling an old Kubernetes manifest out of a company wiki from three years ago, running `kubectl apply -f old-job.yaml`, and getting slapped with:

```text
error: resource mapping not found for name: "nightly-cleanup"
no matches for kind "CronJob" in version "batch/v1beta1"
```

Nothing is wrong with your cluster. You just ran into **Kubernetes API evolution**—a specific competency in CKAD Domain 3 (*Observability & Maintenance*).

> [!NOTE]
> **Vocabulary Box — New Terms Here**
> - **`apiVersion`** — The `<group>/<version>` header at line 1 of every Kubernetes YAML file (e.g., `batch/v1` or `networking.k8s.io/v1`) telling `kube-apiserver` which schema version to expect.
> - **`Kind`** — The type of Kubernetes object you're defining (e.g., `Pod`, `Deployment`, `CronJob`, `Ingress`).
> - **GA (General Availability)** — A stable, production-ready version (`v1` or `v2`) guaranteed not to break unexpectedly.
> - **Deprecated vs. Removed** — *Deprecated* means "still works for now, stop using it"; *Removed* means the API server rejects it completely.
> - **`--dry-run=server`** — Sends your YAML to `kube-apiserver` to validate the schema and admission rules *without* actually saving or creating anything.

---

## The Mental Model: How Kubernetes Graduates Features

Kubernetes rarely invents a feature and locks its schema forever on day one. Instead, APIs grow up through three stages—just like software releases:

1. **Alpha (`v1alpha1`) — "Experimental lab"**
   Think of alpha APIs as prototypes. They are usually turned off by default and can change shape or disappear between releases without warning.
2. **Beta (`v1beta1`) — "Public preview"**
   Well-tested and widely used, so teams often copy beta YAML into their repos. Once the feature graduates to Stable, Kubernetes marks the beta version *deprecated* and removes it a few releases later so the codebase doesn't carry dead weight forever.
3. **Stable / GA (`v1`, `v2`) — "Built to last"**
   Production-grade and backwards-compatible long-term.

When a cluster upgrades past a removal version, `kube-apiserver` simply stops recognizing the old `apiVersion` string—which is why your old manifest gets rejected at the door.

---

## The Classics You'll See in Real Life (and on CKAD)

You don't need to memorize a giant historical chart—just recognize the handful of upgrades that show up constantly:

- **`CronJob`**: moved from `batch/v1beta1` → **`batch/v1`** (almost identical fields—usually a one-line `apiVersion` fix).
- **`Ingress`**: moved from `extensions/v1beta1` / `networking.k8s.io/v1beta1` → **`networking.k8s.io/v1`**. *Watch out:* the schema actually changed here! You now need:
  - `spec.ingressClassName` instead of the old `kubernetes.io/ingress.class` annotation
  - `pathType: Prefix` (or `Exact`) on every path
  - `backend.service.name` + `backend.service.port.number` instead of the old flat `serviceName` / `servicePort`.
- **`Deployment` / `DaemonSet` / `ReplicaSet`**: moved from `extensions/v1beta1` / `apps/v1beta1` → **`apps/v1`** (`spec.selector` became mandatory).
- **`PodDisruptionBudget`**: moved from `policy/v1beta1` → **`policy/v1`**.
- **`PodSecurityPolicy` (`policy/v1beta1`)**: wasn't renamed—it was **retired completely** and replaced by namespace Pod Security Admission labels (`pod-security.kubernetes.io/enforce: restricted`) and container `securityContext`.

---

## The 60-Second Rescue Recipe (No Memorization Needed)

Whenever `kubectl apply` rejects an old manifest on the exam, run these 4 steps calmly:

1. **Ask the cluster what `apiVersion` it speaks for that Kind:**
   ```bash
   kubectl api-resources | grep -i cronjob
   ```
   Read the `APIVERSION` column (e.g., `batch/v1`). Update `apiVersion:` in your YAML.

2. **Test-validate against the live server without changing anything:**
   ```bash
   kubectl apply --dry-run=server -f manifest.yaml
   ```
   If only `apiVersion` changed, this succeeds immediately!

3. **If fields changed too (like `Ingress`), ask `kubectl explain` for the new shape:**
   ```bash
   kubectl explain ingress.spec.rules.http.paths.backend
   ```
   Fix the highlighted fields and re-run `--dry-run=server`.

4. **Apply for real and confirm it's registered:**
   ```bash
   kubectl apply -f manifest.yaml
   kubectl get <kind> -n <namespace>
   ```

You'll practice this exact rescue hands-on in **Module 05** (and under the clock in **Module 10**).
