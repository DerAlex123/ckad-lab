# Module 06 — Security, RBAC, Quotas, Scheduling & CRDs

> Namespace: `ckad-m06` · ⏱ Estimated Duration: **~2h 45m** · CKAD: Application Environment, Configuration and Security (25%) · Reference: [Plain-English Glossary](../../docs/glossary.md)

## The Problem Today *(~10 min)*

In **Module 05**, you made TaskPulse observable and self-healing. Then the Security & Platform team ran a pre-launch audit and dropped four red flags on your desk:

1. Any workload in `ckad-m06` can claim unlimited CPU and memory — one runaway Pod could starve the whole cluster.
2. Pods are using the `default` ServiceAccount instead of a least-privilege identity (only the exact permissions needed, nothing more).
3. `taskpulse-api:2.0` is running as Linux `root` on a writable root filesystem and landing on arbitrary worker nodes.
4. Platform engineering installed a custom **`AppRelease`** resource in the cluster, and your team needs to register `taskpulse-v2` with it.

> [!NOTE]
> **Vocabulary Box — The Three API Server Security Gates**
> - **Authentication (AuthN)** — Gate 1 (*"Who are you?"*): Proving an identity to `kube-apiserver`, such as a human user's certificate or a Pod's ServiceAccount **JWT** (JSON Web Token — a signed digital ID card).
> - **Authorization (AuthZ)** — Gate 2 (*"What can you touch?"*): Checking whether that verified identity has permission (via RBAC rules, covered in Part 2) to perform the requested action.
> - **Admission Control** — Gate 3 (*"Does it obey cluster rules?"*): Final gatekeeper plugins that can auto-fill missing fields (mutating) or reject unsafe/over-budget objects (validating) before saving anything to **`etcd`** (Kubernetes' central cluster database).
>
> *Need a refresher on earlier terms? Check the [Plain-English Glossary](../../docs/glossary.md).*

### How `kube-apiserver`'s 3-Stage Pipeline Protects Your Cluster

Every single `kubectl` command and every API call made by a Pod travels through the exact same **3-stage security pipeline** inside `kube-apiserver` before a single byte is ever saved to `etcd`:

```mermaid
flowchart LR
    REQ["API Request<br/>(User cert or Pod SA JWT)"] --> G1["1. AuthN<br/>Who are you?<br/>(401 if unknown)"]
    G1 --> G2["2. AuthZ / RBAC<br/>What can you touch?<br/>(403 if not allowed)"]
    G2 --> G3A["3a. Mutating Admission<br/>Auto-fill defaults<br/>(LimitRanger)"]
    G3A --> G3B["3b. Schema + Validating<br/>Enforce hard rules<br/>(OpenAPI + ResourceQuota)"]
    G3B --> ETCD[("etcd<br/>(Saved!)")]
```

1. **Stage 1 — Authentication (AuthN):** `kube-apiserver` checks your credentials (for humans using `kubectl`, usually an X.509 client certificate inside `~/.kube/config`; for Pods, a short-lived signed JWT mounted from a `ServiceAccount`). Unknown or expired credentials stop immediately with **`401 Unauthorized`**.
2. **Stage 2 — Authorization (AuthZ / RBAC):** Now that the server knows *who* you are (e.g., `system:serviceaccount:ckad-m06:taskpulse-sa`), it checks whether any `RoleBinding` or `ClusterRoleBinding` explicitly allows that action (`verb`) on that `resource`. Kubernetes RBAC is **deny-by-default** — no matching rule means **`403 Forbidden`**.
3. **Stage 3 — Admission Control (Mutating → Schema → Validating):** Even an authorized request must obey cluster policy! First, **Mutating** admission plugins (like `LimitRanger`) can *rewrite* your YAML on the fly to inject missing default `requests`/`limits`. Next, **OpenAPI Schema Validation** verifies field names, types, and CRD rules. Finally, **Validating** admission plugins (like `ResourceQuota`) check whether the final object fits inside your namespace budget. Only if **every** stage succeeds does `kube-apiserver` persist the object to **`etcd`**!

### Spin Up Your Lab First

Initialize `ckad-m06`, confirm the worker node labels (`tier=frontend` vs `tier=backend`), and inspect the intentionally insecure example manifest:

```bash
cd ~/ckad-lab/modules/06-security-rbac-and-quotas
./setup.sh
kubectl get nodes -L tier
cat starter/taskpulse-insecure.yaml
```

Notice `ckad-lab-worker` is labeled `tier=frontend` and `ckad-lab-worker2` is labeled `tier=backend`. Let's tackle the three security gates in order, harden & schedule TaskPulse, and finish with the custom `AppRelease` resource!

---

## Part 1: Namespace Fire Code — `LimitRange`, `ResourceQuota` & QoS *(~35 min)*

> [!NOTE]
> **Vocabulary Box — New Terms in Part 1**
> - **`resources.requests`** — The minimum CPU and memory guaranteed to a container; `kube-scheduler` uses this number to pick a node with enough room.
> - **`resources.limits`** — The hard ceiling a container can never cross: hit a CPU limit and the container slows down (*throttled*); hit a memory limit and the kernel kills it (`OOMKilled`, Exit `137`).
> - **QoS Class (`Guaranteed`, `Burstable`, `BestEffort`)** — *Quality of Service* priority tier Kubernetes assigns every Pod to decide who gets evicted first if a node runs low on RAM: **`Guaranteed`** (`requests == limits` on all CPU & memory → evicted *last*), **`Burstable`** (some requests/limits set, not all equal → evicted *second*), **`BestEffort`** (none set → evicted *first*).
> - **`LimitRange`** — A namespace rule that stamps default `requests` and `limits` onto any container that omits them (and can enforce per-container min/max sizes).
> - **`ResourceQuota`** — A namespace-wide budget capping the *combined total* of objects (like max Pods) and CPU/memory requests and limits across all workloads in that namespace.
>
> *Need a refresher on earlier terms? Check the [Plain-English Glossary](../../docs/glossary.md).*

### How Linux cgroups Enforce `requests` vs. `limits` (and Assign QoS Classes)

Since you already know Linux, Kubernetes resource controls are much less mysterious than they look — `kubelet` simply translates your YAML into **Linux cgroups (control groups)** on the worker node:

- **CPU (`requests.cpu` vs `limits.cpu`) — *Compressible* resource:**
  - `requests.cpu` (e.g., `50m` = 5% of one core) tells `kube-scheduler` how much CPU must be free to place the Pod, and configures the Linux CFS share weight (`cpu.weight` in cgroup v2) so the container gets its fair slice when the node is busy.
  - `limits.cpu` (e.g., `200m`) sets the Linux CFS hard bandwidth cap (`cpu.max`). Because CPU is compressible, hitting your CPU limit **never kills the container** — the Linux scheduler simply **throttles** (pauses) it until the next 100ms quota window!
- **Memory (`requests.memory` vs `limits.memory`) — *Incompressible* resource:**
  - `requests.memory` (e.g., `64Mi`) guarantees room during scheduling.
  - `limits.memory` (e.g., `128Mi`) writes directly to the cgroup's `memory.max`. Because you can't "throttle" RAM pages already allocated, crossing `limits.memory` triggers the Linux kernel **OOM killer**, which sends `SIGKILL` (`Exit Code 137`, `OOMKilled` — just like `broken-oom` in Module 05!).

Based on how you set `requests` and `limits` across all containers in a Pod, Kubernetes automatically assigns a **QoS (Quality of Service) class** that sets each container's Linux `oom_score_adj` and controls eviction order if a node runs dangerously low on RAM:

| QoS Class | Exact Condition | Eviction Priority Under Node Memory Pressure |
| :--- | :--- | :--- |
| **`Guaranteed`** | **Every** container sets **both** CPU and memory `requests` & `limits`, AND `requests == limits` for both | **Evicted LAST** (highest protection) |
| **`Burstable`** | At least one container sets a CPU or memory `request` or `limit`, but does not meet `Guaranteed` (e.g., `50m` req / `200m` limit) | **Evicted SECOND** |
| **`BestEffort`** | **No** container sets any CPU or memory `requests` or `limits` at all | **Evicted FIRST** |

### How `LimitRange` (Per-Container) and `ResourceQuota` (Namespace Sum) Work Together

Think of `LimitRange` and `ResourceQuota` as two halves of a building's fire code:
- **`LimitRange`** acts **per container** (Stage 3a **Mutating** admission): if a developer forgets to write a `resources:` block, `LimitRanger` automatically stamps `defaultRequest` (default **requests**) and `default` (default **limits**) onto the container before the Pod moves forward! *(Watch the naming quirk: `default:` means default **limits**, while `defaultRequest:` means default **requests**!)*
- **`ResourceQuota`** acts on the **entire namespace sum** (Stage 3b **Validating** admission): it adds up every Pod's `requests` and `limits` in that namespace and rejects any new Pod that would push the total past `spec.hard`.

> **Before You Run It — Predict!**
> Suppose you create a `ResourceQuota` capping `requests.cpu` and `limits.memory` in `ckad-m06`, and then a teammate deploys a bare Pod with **no `resources:` block at all**.
> **What happens (A) if there is NO `LimitRange` in `ckad-m06`, versus (B) if your `default-limits` `LimitRange` IS present?**
> Lock in your guess!

> **Exam Trap — Quota Without Defaults (Order of Admission Matters!):**
> ```text
> ❌ ResourceQuota alone + bare Pod        ──► 403 Forbidden: must specify limits.cpu, requests.cpu...
> ✅ LimitRange + ResourceQuota + bare Pod ──► Stage 3a LimitRanger injects defaults FIRST,
>                                              THEN Stage 3b ResourceQuota validates and accepts!
> ```

---

### Worked Example (Read This First!): Annotated `LimitRange` + `ResourceQuota`

Study this complete, line-by-line annotated governance manifest for a parallel demo namespace (`demo-team`). Notice how both objects live in the core `v1` API group and can be placed in one YAML file separated by `---`:

```yaml
apiVersion: v1                      # <-- LimitRange is in core v1
kind: LimitRange
metadata:
  name: demo-defaults
  namespace: demo-team
spec:
  limits:                           # <-- List of per-object limit rules
    - type: Container               # <-- Applies to each individual container (could also be Pod or PVC)
      defaultRequest:               # <-- Auto-injected into container.resources.requests if omitted
        cpu: 100m                   # <-- 0.1 CPU core
        memory: 128Mi
      default:                      # <-- Auto-injected into container.resources.limits if omitted!
        cpu: 300m
        memory: 256Mi
---
apiVersion: v1                      # <-- ResourceQuota is also in core v1
kind: ResourceQuota
metadata:
  name: demo-quota
  namespace: demo-team
spec:
  hard:                             # <-- Strict namespace-wide maximums (values quoted as strings)
    pods: "20"                      # <-- Max 20 Pods total in this namespace
    requests.cpu: "2"               # <-- Sum of all containers' CPU requests <= 2 cores
    requests.memory: "2Gi"          # <-- Sum of all containers' memory requests <= 2 GiB
    limits.cpu: "4"                 # <-- Sum of all containers' CPU limits <= 4 cores
    limits.memory: "4Gi"            # <-- Sum of all containers' memory limits <= 4 GiB
```

*(Speed trick for the CKAD exam: you can generate a `ResourceQuota` YAML in one imperative command with `kubectl -n <ns> create quota <name> --hard=pods=10,requests.cpu=1,... --dry-run=client -o yaml`, while `LimitRange` is short and easy to check with `kubectl explain limitrange.spec.limits`!)*

---

### Mission 1: Enforce Namespace Governance (`default-limits` + `ns-quota`)

Here is what `verify.sh` checks for Mission 1 in namespace **`ckad-m06`**:
- **`LimitRange`** named **`default-limits`** (`type: Container`):
  - `defaultRequest`: `cpu: 50m`, `memory: 64Mi`
  - `default`: `cpu: 200m`, `memory: 128Mi`
- **`ResourceQuota`** named **`ns-quota`** (`spec.hard`):
  - `pods: "10"`, `requests.cpu: "1"`, `requests.memory: "1Gi"`, `limits.cpu: "2"`, `limits.memory: "2Gi"`

Follow these steps in order:

#### Step 1 — Create `governance.yaml`

Write both `default-limits` and `ns-quota` into `governance.yaml`:

```bash
cat <<'EOF' > governance.yaml
apiVersion: v1
kind: LimitRange
metadata:
  name: default-limits
  namespace: ckad-m06
spec:
  limits:
    - type: Container
      defaultRequest:
        cpu: 50m
        memory: 64Mi
      default:
        cpu: 200m
        memory: 128Mi
---
apiVersion: v1
kind: ResourceQuota
metadata:
  name: ns-quota
  namespace: ckad-m06
spec:
  hard:
    pods: "10"
    requests.cpu: "1"
    requests.memory: "1Gi"
    limits.cpu: "2"
    limits.memory: "2Gi"
EOF
```

#### Step 2 — Apply and Inspect Both Policies

```bash
kubectl apply -f governance.yaml
kubectl -n ckad-m06 describe limitrange default-limits
kubectl -n ckad-m06 describe resourcequota ns-quota
```

**Healthy checkpoint:** `describe limitrange` shows `Default Request: 50m / 64Mi` and `Default Limit: 200m / 128Mi`, and `describe resourcequota` shows all 5 hard caps with `Used: 0`.

#### Your Turn (Small Tweak) — Prove Stage 3a Mutating Admission Live!

Launch a quick bare Pod with **no** `--requests` or `--limits` flags, inspect the `resources:` block that `LimitRanger` silently injected into it, and then clean it up:

```bash
kubectl -n ckad-m06 run test-defaults --image=taskpulse-api:1.0 --image-pull-policy=IfNotPresent --restart=Never
kubectl -n ckad-m06 get pod test-defaults -o jsonpath='{.spec.containers[0].resources}{"\n"}'
kubectl -n ckad-m06 delete pod test-defaults
```

You should literally see `{"limits":{"cpu":"200m","memory":"128Mi"},"requests":{"cpu":"50m","memory":"64Mi"}}` stamped automatically onto the bare Pod!

---

## Part 2: AuthN & AuthZ — Who Are You and What Can You Touch? *(~35 min)*

> [!NOTE]
> **Vocabulary Box — New Terms in Part 2**
> - **`ServiceAccount` (`sa`)** — A Kubernetes identity badge assigned to Pods (rather than humans) so workloads can authenticate to `kube-apiserver` using a short-lived token.
> - **`automountServiceAccountToken`** — A boolean setting on a Pod or ServiceAccount (`true` by default) that controls whether Kubernetes automatically mounts an API token inside the container; set it to `false` if a Pod never calls the Kubernetes API.
> - **RBAC** — *Role-Based Access Control*: Kubernetes' deny-by-default, purely additive permission system that grants explicit actions (`verbs`) on objects (`resources`) to identities.
> - **`Role` vs. `ClusterRole`** — Rulebooks defining allowed permissions: a **`Role`** applies inside a single namespace, while a **`ClusterRole`** applies cluster-wide (or acts as a reusable permission template).
> - **`RoleBinding` vs. `ClusterRoleBinding`** — Connectors that assign a `Role` or `ClusterRole` to a user, group, or `ServiceAccount`: a **`RoleBinding`** grants permissions *only inside its own namespace* (even when referencing a `ClusterRole`), while a **`ClusterRoleBinding`** grants them across every namespace.
> - **`apiGroups` (`""` = core group)** — The API category a resource lives in for RBAC rules; core resources (`pods`, `services`, `secrets`, `configmaps`) use the empty string `""` (never `"core"`), while Deployments use `"apps"`.
> - **`verbs`** — The specific actions an RBAC rule allows on a resource, such as `get` (read one), `list` (read all), `watch` (stream changes), `create`, `update`, `patch`, or `delete`.
> - **`kubectl auth can-i --as=...`** — Kubernetes' built-in permission checker that returns `yes` or `no` while impersonating another identity (e.g., `--as=system:serviceaccount:ckad-m06:taskpulse-sa`).
>
> *Need a refresher on earlier terms? Check the [Plain-English Glossary](../../docs/glossary.md).*

### How `ServiceAccount` Tokens + `Role` + `RoleBinding` Fit Together

Every Kubernetes namespace automatically creates a `default` ServiceAccount. If a Pod doesn't specify `serviceAccountName`, it uses `default` — which is bad security hygiene because granting permissions to `default` accidentally gives those powers to *every* Pod in the namespace!

Here is what happens when you give a Pod its own dedicated `ServiceAccount` (`taskpulse-sa`):

1. **Token Projection (AuthN):** When `kubelet` starts a Pod with `serviceAccountName: taskpulse-sa` (and `automountServiceAccountToken` not set to `false`), Kubernetes mounts a short-lived, cryptographically signed JWT token at `/var/run/secrets/kubernetes.io/serviceaccount/token` (along with the cluster CA certificate `ca.crt` and current `namespace`).
2. **Identity Verification:** When code inside the Pod calls `https://kubernetes.default.svc`, `kube-apiserver` validates the JWT signature and resolves the caller's username to **`system:serviceaccount:<namespace>:<sa-name>`** (here, `system:serviceaccount:ckad-m06:taskpulse-sa`).
3. **RBAC Evaluation (AuthZ):** `kube-apiserver` searches `RoleBindings` in the target namespace (and `ClusterRoleBindings` cluster-wide) for any binding listing that subject, follows its `roleRef` to the `Role`/`ClusterRole`, and checks if **any** rule matches the requested `(apiGroup, resource, verb)`. Because RBAC is **deny-by-default** and **purely additive** (there are no "deny" rules), omitting a resource or verb automatically forbids it!

```text
  Subject (Who)                  Binding (Connects)             Role (Permissions)
┌────────────────────┐      ┌──────────────────────────┐      ┌───────────────────────────┐
│ ServiceAccount:    │◀─────│ RoleBinding:             │─────▶│ Role: pod-viewer          │
│ taskpulse-sa       │      │ taskpulse-sa-viewer      │      │ apiGroups: [""]           │
│ (ns: ckad-m06)     │      │ (ns: ckad-m06)           │      │ resources: ["pods"]       │
└────────────────────┘      └──────────────────────────┘      │ verbs: [get, list, watch] │
                                                              └───────────────────────────┘
```

#### Scope Quick-Reference (`Role` vs `ClusterRole` × `RoleBinding` vs `ClusterRoleBinding`)

| Rulebook (`roleRef`) | Binding Kind | Resulting Scope |
| :--- | :--- | :--- |
| **`Role`** (in `ckad-m06`) | **`RoleBinding`** (in `ckad-m06`) | Permissions apply **ONLY in `ckad-m06`** |
| **`ClusterRole`** (cluster-wide template) | **`RoleBinding`** (in `ckad-m06`) | Permissions apply **ONLY in `ckad-m06`** *(reusable pattern!)* |
| **`ClusterRole`** | **`ClusterRoleBinding`** | Permissions apply **across ALL namespaces & cluster-scoped objects (like Nodes)** |
| **`Role`** | **`ClusterRoleBinding`** | ❌ Invalid! A `ClusterRoleBinding` can only reference a `ClusterRole` |

> **Exam Trap — The Core API Group Name:**
> ```yaml
> # ❌ Broken: There is NO apiGroup called "core" — core objects won't match!
> rules:
>   - apiGroups: ["core"]
>     resources: ["pods"]
>     verbs: ["get", "list", "watch"]
>
> # ✅ Fixed: Core resources (pods, services, secrets, configmaps) use the empty string ""
> #    (while deployments live in "apps", and jobs/cronjobs live in "batch")
> rules:
>   - apiGroups: [""]
>     resources: ["pods"]
>     verbs: ["get", "list", "watch"]
> ```

---

### Worked Example (Read This First!): Annotated RBAC Trio (YAML & Fast CLI)

Here is the complete 3-object RBAC setup for a parallel demo identity (`demo-sa` allowed to read `configmaps` in `default`):

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: demo-sa                        # <-- The Pod identity badge
  namespace: default
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: config-reader                  # <-- Rulebook name (scoped to namespace 'default')
  namespace: default
rules:
  - apiGroups: [""]                    # <-- Core API group (empty string!)
    resources: ["configmaps"]          # <-- Plural resource name (check with `kubectl api-resources`)
    verbs: ["get", "list"]             # <-- ONLY read actions; create/delete are automatically denied!
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: demo-sa-config-reader          # <-- Connects subject -> Role
  namespace: default
subjects:                              # <-- WHO receives the permissions
  - kind: ServiceAccount
    name: demo-sa
    namespace: default
roleRef:                               # <-- WHICH Role to grant (immutable after creation!)
  kind: Role
  name: config-reader
  apiGroup: rbac.authorization.k8s.io
```

And here is the **exact same 3 objects** created in 5 seconds using imperative `kubectl` commands (CKAD exam speed gold!):

```bash
kubectl -n default create sa demo-sa
kubectl -n default create role config-reader --verb=get,list --resource=configmaps
kubectl -n default create rolebinding demo-sa-config-reader \
  --role=config-reader --serviceaccount=default:demo-sa
```

---

### Mission 2: Wire Up Least-Privilege RBAC

Here is what `verify.sh` checks for Mission 2 in namespace **`ckad-m06`**:
- **`ServiceAccount`** named **`taskpulse-sa`**
- **`Role`** named **`pod-viewer`** granting **ONLY** `get`, `list`, `watch` on **`pods`** (core group `""`)
- **`RoleBinding`** named **`taskpulse-sa-viewer`** binding `pod-viewer` to `taskpulse-sa`
- `kubectl auth can-i`: `get/list/watch pods` → **`yes`**; `delete pods` & `get secrets` → **`no`**

Follow these steps in order:

#### Step 1 — Create the ServiceAccount, Role, and RoleBinding

Run these three imperative commands (each creates one exact RBAC object in `ckad-m06`):

```bash
kubectl -n ckad-m06 create sa taskpulse-sa
kubectl -n ckad-m06 create role pod-viewer --verb=get,list,watch --resource=pods
kubectl -n ckad-m06 create rolebinding taskpulse-sa-viewer \
  --role=pod-viewer --serviceaccount=ckad-m06:taskpulse-sa
```

#### Step 2 — Inspect the Generated YAML to See What Kubernetes Built

```bash
kubectl -n ckad-m06 get role pod-viewer -o yaml
kubectl -n ckad-m06 get rolebinding taskpulse-sa-viewer -o yaml
```

Notice how `--resource=pods` automatically placed `apiGroups: [""]` (core group) into `pod-viewer`, and `--serviceaccount=ckad-m06:taskpulse-sa` populated `subjects:` cleanly!

#### Step 3 — Verify Both Allowed AND Denied Actions (`kubectl auth can-i`)

Never guess whether your RBAC works — test it live using Kubernetes' built-in impersonation checker:

```bash
SA="system:serviceaccount:ckad-m06:taskpulse-sa"
kubectl auth can-i get pods    --as="$SA" -n ckad-m06   # Expected: yes
kubectl auth can-i list pods   --as="$SA" -n ckad-m06   # Expected: yes
kubectl auth can-i watch pods  --as="$SA" -n ckad-m06   # Expected: yes
kubectl auth can-i delete pods --as="$SA" -n ckad-m06   # Expected: no
kubectl auth can-i get secrets --as="$SA" -n ckad-m06   # Expected: no
```

#### Your Turn (Small Tweak)

Prove that a namespaced `RoleBinding` never leaks permissions across namespaces! Test whether `taskpulse-sa` can `get pods` in the `default` namespace:

```bash
kubectl auth can-i get pods --as="system:serviceaccount:ckad-m06:taskpulse-sa" -n default
```

It returns **`no`** — because `pod-viewer` and `taskpulse-sa-viewer` live strictly inside `ckad-m06`!

> **Real CKAD Exam Pattern — Fixing RBAC From a Pod's Error Logs:**
> On the exam, you often won't be handed a neat checklist of verbs and resources — instead, you'll be told *"Deployment `monitor` in namespace `prod` is failing to query the API; fix it."* Always run `kubectl logs` first! A Kubernetes RBAC `403 Forbidden` log line hands you the entire answer on a silver platter:
>
> ```text
> Error: pods is forbidden: User "system:serviceaccount:prod:default" cannot list resource "pods" in API group "" in the namespace "prod"
> ```
>
> Read the exact clues right out of that single line — `namespace=prod`, current SA=`default`, verb=`list`, resource=`pods`, API group=`""` — and execute this **4-step reflex**:
> 1. **Create a dedicated ServiceAccount** (don't grant powers to `default` unless the prompt explicitly asks):
>    `kubectl -n prod create sa monitor-sa`
> 2. **Create (or reuse an existing) `Role`** matching the exact **verb**, **resource**, and **API group** from the error (`""` = core group):
>    `kubectl -n prod create role pod-lister --verb=list --resource=pods`
> 3. **Create a `RoleBinding`** linking that `Role` to your `ServiceAccount`:
>    `kubectl -n prod create rolebinding monitor-bind --role=pod-lister --serviceaccount=prod:monitor-sa`
> 4. **Attach `serviceAccountName: monitor-sa` to the Deployment's Pod template** (`kubectl -n prod set serviceaccount deploy/monitor monitor-sa` or edit `spec.template.spec.serviceAccountName`), wait for the rollout, and **re-check `kubectl logs`** to confirm the `403` errors are gone!

---

## Part 3: Locked-Down Badges, Read-Only Desks & Node Placement *(~50 min)*

> [!NOTE]
> **Vocabulary Box — New Terms in Part 3**
> - **`SecurityContext` (Pod vs. Container)** — The security rules for a workload: **Pod-level** sets defaults for every container plus shared volume ownership (`fsGroup`), while **Container-level** adds per-container locks (`readOnlyRootFilesystem`, `allowPrivilegeEscalation`, `capabilities`).
> - **`runAsNonRoot`** — Forces `kubelet` to refuse starting a container if its process tries to run as Linux `root` (User ID `0`).
> - **`runAsUser`** — Sets the exact numeric Linux User ID (`UID`, e.g., `1000`) the container runs under (while **`fsGroup`** sets the Linux Group ID, `GID`, that owns mounted volumes like `/data`).
> - **`readOnlyRootFilesystem`** — Makes the container's main OS filesystem (`/`) strictly read-only so attackers can't alter binaries or drop scripts; the app can only write inside explicitly mounted volumes like `emptyDir`.
> - **`allowPrivilegeEscalation`** — Setting this to `false` blocks a process from ever gaining more privileges than its parent process (such as via Linux `setuid` binaries).
> - **Linux `capabilities` (`drop: ["ALL"]`)** — Individual slices of `root` power built into the Linux kernel (like raw networking or changing file owners); `drop: ["ALL"]` strips away every unneeded kernel power by default.
> - **`nodeAffinity` (`requiredDuringSchedulingIgnoredDuringExecution`)** — Label rules that *attract* Pods onto specific nodes; `requiredDuringSchedulingIgnoredDuringExecution` is a hard rule at scheduling time (the Pod stays `Pending` if no node matches, but isn't evicted if a node's label changes later).
> - **Taint & Toleration** — A **taint** placed on a node *repels* Pods unless they declare a matching **toleration** (remember: a toleration only *allows* a Pod onto that node — it does not force it there!).
>
> *Need a refresher on earlier terms? Check the [Plain-English Glossary](../../docs/glossary.md).*

### What `SecurityContext` Actually Changes in the Linux Kernel

Remember a fundamental Linux fact: **containers are isolated processes sharing the host Linux kernel** (not separate virtual machines). If a container runs as UID `0` (`root`) on a writable filesystem with default kernel capabilities, a single application exploit becomes dramatically easier to turn into a host compromise.

Think of **`securityContext`** as giving a contractor a **locked-down non-admin badge** and a **read-only desk**, plus **one approved locking inbox** (`/data`). Here is what each field actually tells the Linux kernel and `kubelet` to do:

| Kubernetes Field | Scope | Exact Effect Inside Linux / `kubelet` |
| :--- | :--- | :--- |
| **`runAsNonRoot: true`** | Pod or Container | `kubelet` inspects the image/spec before start and **refuses to boot** if the effective UID would be `0` (`root`). |
| **`runAsUser: 1000`** | Pod or Container | Runs the container's Linux process as `UID=1000` (just like `su` / `setuid(1000)` — verifiable with `id`). |
| **`fsGroup: 1000`** | **Pod ONLY** | `kubelet` runs `chgrp` on mounted volumes (like `/data`) to GID `1000`, sets the `setgid` bit, and adds `1000` to the container's supplementary groups so non-root UID `1000` can write files there! |
| **`allowPrivilegeEscalation: false`** | **Container ONLY** | Sets the Linux kernel `PR_SET_NO_NEW_PRIVS` flag on the process — blocking `execve` from ever escalating via `setuid`/`setgid` binaries (like `sudo` or `passwd`). |
| **`capabilities.drop: ["ALL"]`** | **Container ONLY** | Linux splits omnipotent `root` into ~40 discrete kernel privileges (`CAP_NET_RAW`, `CAP_CHOWN`, `CAP_SYS_ADMIN`…). Container runtimes grant ~14 by default; `drop: ["ALL"]` strips every single one! *(If an app genuinely needed one, like binding port 80, you'd drop `ALL` first, then `add: ["NET_BIND_SERVICE"]`.)* |
| **`readOnlyRootFilesystem: true`** | **Container ONLY** | Mounts the container's root overlayfs (`/`) with the Linux `MS_RDONLY` mount flag — any write to `/`, `/etc`, `/usr`, or `/app` fails immediately with `Read-only file system`. Only explicit mounted volumes (like an `emptyDir` at `/data`) remain writable! |

> **Exam Trap — Pod-Level vs Container-Level `securityContext`:**
> Putting a Pod-only field under a container (or vice versa) causes an instant validation error!
> ```yaml
> # ❌ Broken: fsGroup does NOT exist on containers; capabilities does NOT exist on Pods!
> spec:
>   securityContext:
>     capabilities: { drop: ["ALL"] }       # wrong level!
>   containers:
>     - name: api
>       securityContext:
>         fsGroup: 1000                     # wrong level!
>
> # ✅ Fixed: Split cleanly by level
> spec:
>   securityContext:                        # POD level
>     runAsNonRoot: true
>     runAsUser: 1000
>     fsGroup: 1000                         # sets GID 1000 on mounted volumes like /data
>   containers:
>     - name: api
>       securityContext:                    # CONTAINER level
>         allowPrivilegeEscalation: false
>         readOnlyRootFilesystem: true
>         capabilities:
>           drop: ["ALL"]
> ```
>
> **Exam Trap — Merging Into an Existing `securityContext` + Adding Specific `capabilities`:**
> When an exam prompt asks you to modify an **existing** Deployment (for example, *"add `NET_BIND_SERVICE` so this non-root container can bind port 80"* or *"grant `SYS_TIME` to adjust system clocks"*), **never blindly overwrite or delete existing `securityContext` fields** (like `runAsUser`, `readOnlyRootFilesystem`, or `capabilities.drop`)! Always inspect the current YAML first and **merge** your new field cleanly alongside what's already there:
> ```yaml
> # ❌ Broken: Replacing the container's securityContext wipes existing hardening fields!
>       securityContext:
>         capabilities:
>           add: ["NET_BIND_SERVICE"]        # Accidentally deleted runAsNonRoot / drop: ["ALL"]!
>
> # ✅ Fixed: Preserve every existing field AND merge capabilities cleanly!
>       securityContext:
>         allowPrivilegeEscalation: false    # <-- Kept intact!
>         readOnlyRootFilesystem: true       # <-- Kept intact!
>         capabilities:
>           drop: ["ALL"]                    # <-- Strip every default root capability first...
>           add: ["NET_BIND_SERVICE"]        # <-- ...then add back ONLY the one power needed (e.g. port 80, or SYS_TIME)!
> ```

### How `nodeAffinity` vs. `taints` & `tolerations` Steer `kube-scheduler`

Whenever a new Pod is created with no `nodeName`, **`kube-scheduler`** picks a worker node in **two phases**:
1. **Filtering (Hard Rules):** Eliminates every node that *cannot* run the Pod (insufficient CPU/RAM `requests`, failed `requiredDuringScheduling...` affinity rules, or an untolerated `NoSchedule` taint). If zero nodes survive filtering, the Pod stays **`Pending`**.
2. **Scoring (Soft Rules):** Ranks all surviving nodes (using `preferredDuringScheduling...` weights, resource balance, etc.) and binds the Pod to the highest-scoring node.

Two complementary mechanisms let you control that decision — always remember **attraction vs. repulsion**:

- **Attraction — `nodeAffinity` (on the Pod):** Pulls a Pod toward nodes with matching labels using rich operators (`In`, `NotIn`, `Exists`, `DoesNotExist`, `Gt`, `Lt`).
  - **`requiredDuringSchedulingIgnoredDuringExecution`**: **Hard filter** at scheduling time (if no node matches, Pod stays `Pending`), and `IgnoredDuringExecution` means if someone changes the node's label *later*, the already-running Pod is **not** evicted.
  - **`preferredDuringSchedulingIgnoredDuringExecution`**: **Soft scoring preference** (weighted `1–100`) — scheduler prefers matching nodes, but still places the Pod elsewhere if needed.
- **Repulsion — `taints` (on the Node) & `tolerations` (on the Pod):** A taint on a node (e.g., `kubectl taint nodes gpu-node dedicated=gpu:NoSchedule`) **repels** all Pods that don't declare a matching `toleration`.
  - Three taint effects: **`NoSchedule`** (hard — don't schedule new Pods), **`PreferNoSchedule`** (soft — avoid if possible), **`NoExecute`** (hard — don't schedule AND **evict** existing non-tolerating Pods!).
  - **Classic CKAD Trap:** A `toleration` only *permits* a Pod onto a tainted node — it does **NOT** force it there! To dedicate a node exclusively to one workload, combine a Node Taint + Pod Toleration **with** `nodeAffinity`. *(We keep our shared kind worker nodes untainted so other labs keep running smoothly, and practice real hard scheduling via `nodeAffinity` onto `tier=backend`.)*

> **Before You Run It — Predict!**
> Suppose you enable `readOnlyRootFilesystem: true` on `taskpulse-api:2.0` **without** mounting an `emptyDir` at `/data` (or without `fsGroup: 1000`).
> **Will the Pod fail immediately at startup, or only when a user sends `POST /tasks`? Why?**
> Think about what `taskpulse-api` writes and when!

---

### Worked Example (Read This First!): Annotated Hardened & Scheduled Deployment

Read every indentation level of this parallel demo Deployment (**`demo-hardened`**) carefully — Mission 3 follows this exact blueprint:

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: demo-hardened
  namespace: default
spec:
  replicas: 1
  selector:
    matchLabels:
      app: demo-hardened
  template:
    metadata:
      labels:
        app: demo-hardened
    spec:
      serviceAccountName: demo-sa              # <-- Pod-level: least-privilege identity
      securityContext:                         # <-- POD-level securityContext!
        runAsNonRoot: true                     # <-- Refuse UID 0
        runAsUser: 1000                        # <-- Run process as UID 1000
        fsGroup: 1000                          # <-- Own mounted volumes (/cache) with GID 1000
      affinity:                                # <-- Pod-level scheduling rules
        nodeAffinity:
          requiredDuringSchedulingIgnoredDuringExecution:   # <-- Hard rule at schedule time
            nodeSelectorTerms:                 # <-- List of OR terms
              - matchExpressions:              # <-- List of AND expressions
                  - key: tier                  # <-- Node label key
                    operator: In               # <-- Value must be in the list below
                    values:
                      - backend                # <-- Matches ckad-lab-worker2!
      containers:
        - name: web
          image: demo-app:2.0
          imagePullPolicy: IfNotPresent
          ports:
            - containerPort: 8080
          securityContext:                     # <-- CONTAINER-level securityContext!
            allowPrivilegeEscalation: false    # <-- Kernel PR_SET_NO_NEW_PRIVS
            readOnlyRootFilesystem: true       # <-- Mount '/' read-only
            capabilities:
              drop:
                - ALL                          # <-- Strip all Linux kernel capabilities
          resources:                           # <-- Explicit requests & limits (QoS: Burstable)
            requests:
              cpu: 50m
              memory: 64Mi
            limits:
              cpu: 200m
              memory: 128Mi
          volumeMounts:                        # <-- Mount the writable scratch directory inside container
            - name: cache-vol
              mountPath: /cache
      volumes:                                 # <-- Pod-level volume definition (emptyDir)
        - name: cache-vol
          emptyDir: {}
```

---

### Mission 3: Harden & Schedule `taskpulse-secure`

Here is what `verify.sh` checks for Mission 3 in namespace **`ckad-m06`**:
- Deployment **`taskpulse-secure`** (`1` Ready replica, `taskpulse-api:2.0`, `imagePullPolicy: IfNotPresent`, port `8080`)
- **`serviceAccountName: taskpulse-sa`**
- **Pod `securityContext`**: `runAsNonRoot: true`, `runAsUser: 1000`, `fsGroup: 1000`
- **Container `securityContext`**: `allowPrivilegeEscalation: false`, `readOnlyRootFilesystem: true`, `capabilities.drop: ["ALL"]`
- **Explicit `resources`**: `requests` (`50m` / `64Mi`), `limits` (`200m` / `128Mi`)
- **`emptyDir`** volume mounted at **`/data`**
- **`nodeAffinity`** (`requiredDuringSchedulingIgnoredDuringExecution`) matching `tier` `In` `["backend"]` → Pod lands on **`ckad-lab-worker2`**
- Live runtime check: `touch /test-ro` fails (`Read-only file system`), while `POST /tasks` returns HTTP **`201`**

Follow these steps in order:

#### Step 1 — Review the 6 Security Flaws in `starter/taskpulse-insecure.yaml`

Read `starter/taskpulse-insecure.yaml` again — its header comments list the exact 6 flaws we are fixing one by one:
1. Uses `default` SA → switch to **`taskpulse-sa`**
2. Runs as `root` → add Pod **`securityContext`** (`runAsNonRoot: true`, `runAsUser: 1000`, `fsGroup: 1000`)
3. Writable `/`, privilege escalation, default capabilities → add Container **`securityContext`** (`allowPrivilegeEscalation: false`, `readOnlyRootFilesystem: true`, `capabilities.drop: ["ALL"]`)
4. Missing `resources` → add explicit `requests` (`50m`/`64Mi`) & `limits` (`200m`/`128Mi`)
5. Missing `/data` mount → add `emptyDir` volume mounted at **`/data`**
6. Arbitrary node placement → add `affinity.nodeAffinity` requiring **`tier` `In` `["backend"]`**

#### Step 2 — Write the Hardened `taskpulse-secure.yaml`

Create `taskpulse-secure.yaml` with every layer cleanly in place (notice the name and `app:` labels are updated from `taskpulse-insecure` to **`taskpulse-secure`**):

```bash
cat <<'EOF' > taskpulse-secure.yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: taskpulse-secure
  namespace: ckad-m06
spec:
  replicas: 1
  selector:
    matchLabels:
      app: taskpulse-secure
  template:
    metadata:
      labels:
        app: taskpulse-secure
    spec:
      serviceAccountName: taskpulse-sa
      securityContext:
        runAsNonRoot: true
        runAsUser: 1000
        fsGroup: 1000
      affinity:
        nodeAffinity:
          requiredDuringSchedulingIgnoredDuringExecution:
            nodeSelectorTerms:
              - matchExpressions:
                  - key: tier
                    operator: In
                    values:
                      - backend
      containers:
        - name: api
          image: taskpulse-api:2.0
          imagePullPolicy: IfNotPresent
          ports:
            - containerPort: 8080
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities:
              drop:
                - ALL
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
      volumes:
        - name: data
          emptyDir: {}
EOF
```

#### Step 3 — Apply and Wait for `taskpulse-secure` to Reach `1/1 Ready`

```bash
kubectl apply -f taskpulse-secure.yaml
kubectl -n ckad-m06 rollout status deploy/taskpulse-secure
```

#### Step 4 — Watch What's Happening Under the Hood (Prove Every Layer Live!)

Verify node placement (`ckad-lab-worker2`), non-root UID `1000`, read-only `/`, writable `/data`, and your namespace quota ticking up:

```bash
# 1) Confirm it landed on ckad-lab-worker2 (tier=backend) and runs as UID 1000 (groups includes 1000!):
kubectl -n ckad-m06 get pods -o wide
kubectl -n ckad-m06 exec deploy/taskpulse-secure -- id

# 2) Writing to '/' MUST FAIL with "Read-only file system":
kubectl -n ckad-m06 exec deploy/taskpulse-secure -- touch /test-ro

# 3) Writing via POST /tasks into '/data' MUST SUCCEED (HTTP 201):
kubectl -n ckad-m06 exec deploy/taskpulse-secure -- python3 -c "
import urllib.request, json
req = urllib.request.Request(
    'http://127.0.0.1:8080/tasks',
    data=json.dumps({'title': 'Hardened Pod works!'}).encode(),
    headers={'Content-Type': 'application/json'}
)
print(urllib.request.urlopen(req).status, urllib.request.urlopen('http://127.0.0.1:8080/tasks').read().decode())
"

# 4) Watch ns-quota reflect your exact requests & limits:
kubectl -n ckad-m06 describe resourcequota ns-quota
```

#### Your Turn (Small Tweak)

Check which QoS class Kubernetes assigned to your `taskpulse-secure` Pod:

```bash
kubectl -n ckad-m06 get pod -l app=taskpulse-secure -o jsonpath='{.items[0].status.qosClass}{"\n"}'
```

It prints **`Burstable`** — because `requests` (`50m`/`64Mi`) are smaller than `limits` (`200m`/`128Mi`)! *(If they were equal, it would be `Guaranteed`.)*

> **Wait — why did `taskpulse-api:2.0` boot fine even if `/data` wasn't writable, then crash on `POST /tasks`?**
> Starting the Python server only reads code from `/app`. It isn't until a user sends `POST /tasks` that the app tries to write `/data/tasks.json` — which is why read-only rootfs bugs love hiding until production unless you mount an `emptyDir` (or PVC) with `fsGroup: 1000` and actually test a write!

### Pod Security Standards (PSS) — What Replaced `PodSecurityPolicy`

Older study guides still mention `PodSecurityPolicy` (`PSP`), which was **completely removed** in Kubernetes v1.25. Today, Kubernetes enforces cluster-wide Pod hardening rules natively at Admission Control using **Pod Security Standards (PSS)** applied via simple **Namespace labels**:

> [!NOTE]
> **Vocabulary Box — Pod Security Standards (PSS)**
> - **Pod Security Standards (PSS)** — Three built-in Kubernetes security profiles enforced per namespace by the built-in **Pod Security Admission** controller (replacing removed `PodSecurityPolicy`):
>   - **`privileged`** — Unrestricted (allows everything, including privileged host access).
>   - **`baseline`** — Minimally restrictive; blocks known privilege escalations (like `hostNetwork`, `hostPID`, `privileged: true`) while letting normal apps run out of the box.
>   - **`restricted`** — Heavily hardened best practices (requires `runAsNonRoot: true`, `allowPrivilegeEscalation: false`, `capabilities.drop: ["ALL"]`, and a `seccompProfile`) — notice how `taskpulse-secure` already follows this exact mindset!

Enforcing a PSS profile on a namespace requires zero custom CRDs — just a standard label on the `Namespace` object (using mode `enforce` to reject violating Pods, `warn` to print a warning, or `audit` to log):

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: prod-secure
  labels:
    pod-security.kubernetes.io/enforce: restricted   # <-- Options: privileged | baseline | restricted
```

---

## Part 4: Teaching Kubernetes a Brand-New Noun — CRDs (`AppRelease`) *(~25 min)*

> [!NOTE]
> **Vocabulary Box — New Terms in Part 4**
> - **CRD (Custom Resource Definition)** — An extension blueprint that teaches `kube-apiserver` a brand-new object type (like `AppRelease`) plus a validation schema (OpenAPI v3) so `kubectl` handles it like a native object.
> - **Custom Resource (CR)** — An actual instance of a CRD you create in the cluster (for example, your `AppRelease` object named `taskpulse-v2`).
> - **Operator** — A CRD paired with a custom controller running in the cluster that continuously watches Custom Resources and automates real operations (like database backups or app releases) to match their desired state.
> - **`kubectl explain`** — Prints live, field-by-field documentation for any built-in object or installed CRD straight from the API server (e.g., `kubectl explain apprelease.spec`).
>
> *Need a refresher on earlier terms? Check the [Plain-English Glossary](../../docs/glossary.md).*

### How CRDs & Operators Extend the Kubernetes API

`kube-apiserver` isn't hardcoded to only understand `Pod`, `Deployment`, and `Service`. It is an **extensible REST API server** backed by `etcd`.

When platform engineers install a **`CustomResourceDefinition` (`CRD`)** into the cluster, three things happen automatically:
1. **`kube-apiserver` registers a brand-new REST endpoint** (here, `/apis/taskpulse.io/v1alpha1/namespaces/<ns>/appreleases`), plus shorthand aliases (`ar`) and custom table columns (`additionalPrinterColumns`) for `kubectl get`.
2. **Built-in OpenAPI v3 Schema Validation:** The CRD defines required fields, data types, min/max numeric limits (e.g., `replicas` between `1` and `20`), and allowed enum values (`canary`, `stable`, `beta`). Any invalid YAML is rejected right at Stage 3b before touching `etcd`!
3. **CRD + Controller = Operator:** By itself, a CRD only stores validated data in `etcd`. When teams also deploy a custom controller loop watching those Custom Resources and automatically reconciling real infrastructure (like provisioning PostgreSQL clusters, renewing TLS certificates via `cert-manager`, or driving progressive canary rollouts), that pair is called an **Operator**.

For the CKAD exam, you never have to write Go controllers — you just need to **discover installed CRDs quickly** and create valid Custom Resources using `kubectl get crd`, `kubectl api-resources`, and `kubectl explain`.

---

### Worked Example (Read This First!): Discovering an Unknown CRD & Writing a CR

Suppose you walk into an unfamiliar cluster and are asked to create a custom resource under API group `taskpulse.io`. Run these three discovery commands first:

```bash
# 1. List all installed CRDs in the cluster
kubectl get crd

# 2. Find exact APIVERSION, KIND, and SHORTNAMES for the API group
kubectl api-resources --api-group=taskpulse.io

# 3. Read the exact required & optional fields directly from the live OpenAPI schema!
kubectl explain apprelease.spec
```

Once `kubectl explain` tells you the exact field names and types, creating a Custom Resource looks just like any normal Kubernetes YAML:

```yaml
apiVersion: taskpulse.io/v1alpha1   # <-- Discovered from `kubectl api-resources`
kind: AppRelease                    # <-- Exact Kind name
metadata:
  name: demo-v1                     # <-- Name of this specific Custom Resource instance
  namespace: default
spec:                               # <-- Validated against the CRD's OpenAPI v3 schema!
  appName: demo-web                 # <-- string (required)
  version: "1.0.0"                  # <-- string (required; quote semantic versions!)
  replicas: 2                       # <-- integer (required; min 1, max 20)
  channel: beta                     # <-- enum: canary | stable | beta
  notes: "Initial beta release"     # <-- optional string
```

---

### Mission 4: Discover & Create `AppRelease` `taskpulse-v2`

Here is what `verify.sh` checks for Mission 4 in namespace **`ckad-m06`**:
- **`AppRelease`** (`apiVersion: taskpulse.io/v1alpha1`) named **`taskpulse-v2`** in **`ckad-m06`**
- `spec.appName: taskpulse-api`, `spec.version: "2.0.0"`, `spec.replicas: 3`, `spec.channel: stable`

Follow these steps in order:

#### Step 1 — Discover the CRD Version, Shortname & Live Schema

```bash
kubectl get crd
kubectl api-resources --api-group=taskpulse.io
kubectl explain apprelease.spec
```

Notice from the output:
- `APIVERSION`: **`taskpulse.io/v1alpha1`**
- `SHORTNAMES`: **`ar`**
- `spec` fields: `appName` (`-required-`), `version` (`-required-`), `replicas` (`-required-`), `channel`, and optional `notes`.

#### Step 2 — Copy and Complete `starter/apprelease-todo.yaml`

```bash
cp starter/apprelease-todo.yaml apprelease.yaml
cat apprelease.yaml
```

Update `apprelease.yaml` with the discovered `apiVersion` and all four required values:

```bash
cat <<'EOF' > apprelease.yaml
apiVersion: taskpulse.io/v1alpha1
kind: AppRelease
metadata:
  name: taskpulse-v2
  namespace: ckad-m06
spec:
  appName: taskpulse-api
  version: "2.0.0"
  replicas: 3
  channel: stable
  notes: "Hardened production release with non-root read-only rootfs."
EOF
```

#### Step 3 — Apply and Inspect Using the Custom Shortname (`ar`)

```bash
kubectl apply -f apprelease.yaml
kubectl -n ckad-m06 get ar
kubectl -n ckad-m06 describe apprelease taskpulse-v2
```

**Healthy checkpoint:** `kubectl -n ckad-m06 get ar` prints a clean custom table showing `NAME: taskpulse-v2`, `APP: taskpulse-api`, `VERSION: 2.0.0`, `REPLICAS: 3`, and `CHANNEL: stable` — all powered by the CRD's `additionalPrinterColumns`!

#### Your Turn (Small Tweak) — Watch OpenAPI Schema Validation Reject Bad Data!

Send an invalid `AppRelease` (`replicas: 99` and `channel: nightly`) with `--dry-run=server` so you can watch `kube-apiserver`'s CRD schema guardrails catch both mistakes immediately:

```bash
cat <<'EOF' | kubectl apply --dry-run=server -f -
apiVersion: taskpulse.io/v1alpha1
kind: AppRelease
metadata:
  name: bad-release
  namespace: ckad-m06
spec:
  appName: taskpulse-api
  version: "2.0.0"
  replicas: 99
  channel: nightly
EOF
```

You should see instant validation errors telling you `spec.replicas` must be `<= 20` and `spec.channel` must be one of `canary`, `stable`, or `beta`!

---

## Verify & Lock It In *(~10 min)*

Run the automated verifier to test your Quota, LimitRange, RBAC rules, hardened Pod runtime behavior, backend scheduling, and `AppRelease` object:

```bash
./verify.sh
```

Once every check passes, review [`solution/solution.md`](solution/solution.md) to compare approaches.

### Teach It Back (Quick Active Recall)

Test yourself out loud before clicking to reveal — explaining it in your own words is what makes it stick:

<details>
<summary>1. You add a <code>ResourceQuota</code> capping <code>requests.cpu</code> in a namespace that has NO <code>LimitRange</code>. What happens when someone submits a bare Pod with no <code>resources:</code> block?</summary>

The API server **rejects the Pod** during Validating Admission Control (`403 Forbidden`), because every container must declare CPU requests to be counted against the quota. Adding a `LimitRange` fixes this because Mutating Admission (`LimitRanger`) stamps defaults onto bare Pods *before* `ResourceQuota` validation runs.
</details>

<details>
<summary>2. Why did <code>taskpulse-secure</code> need BOTH an <code>emptyDir</code> at <code>/data</code> AND <code>fsGroup: 1000</code>?</summary>

`readOnlyRootFilesystem: true` mounts `/` read-only (`MS_RDONLY`), so the app needs an explicit writable mount at `/data` to save `tasks.json`. Meanwhile, `fsGroup: 1000` sets group ownership (`GID 1000`) and write permissions on that mounted volume so the non-root `UID 1000` process can actually write to it.
</details>

<details>
<summary>3. If you create a namespaced <code>RoleBinding</code> in <code>ckad-m06</code> that points to the built-in <code>ClusterRole</code> named <code>view</code>, can that ServiceAccount read Pods in <code>default</code>?</summary>

**No!** A `RoleBinding` always restricts permissions to **its own namespace (`ckad-m06`)**, even when referencing a `ClusterRole`. Reusing standard ClusterRoles via per-namespace RoleBindings is a best practice.
</details>

<details>
<summary>4. A node has taint <code>dedicated=gpu:NoSchedule</code>. You add a matching <code>toleration</code> to a Pod (with no <code>nodeAffinity</code>). Is that Pod guaranteed to schedule onto the GPU node?</summary>

**No!** A toleration only *allows* the Pod onto the tainted node; the scheduler is still free to place it on any untainted node. Pair a toleration with **`nodeAffinity`** to *require* placement on the GPU node.
</details>

---

**Next up → [Module 07: Services & DNS](../07-services-and-dns/README.md):** Your workloads are hardened, governed, and placed cleanly — next, we master `ClusterIP`, `NodePort`, `ExternalName`, Headless Services, and CoreDNS so TaskPulse components find each other effortlessly across namespaces!
