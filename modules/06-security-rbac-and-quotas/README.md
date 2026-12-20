# Module 06 — Security, RBAC, Quotas, Scheduling & CRDs

> Namespace: `ckad-m06` · Time: ~3–4h · CKAD: Application Environment, Configuration and Security (25%) · Reference: [Plain-English Glossary](../../docs/glossary.md)

## The Problem Today

In **Module 05**, you made TaskPulse observable and self-healing. Then the Security & Platform team ran a pre-launch audit and dropped four red flags on your desk:

1. Any workload in `ckad-m06` can claim unlimited CPU and memory — one runaway Pod could starve the whole cluster.
2. Pods are using the `default` ServiceAccount instead of a least-privilege identity (only the exact permissions needed, nothing more).
3. `taskpulse-api:2.0` is running as `root` on a writable root filesystem and landing on arbitrary worker nodes.
4. Platform engineering installed a custom **`AppRelease`** resource in the cluster, and your team needs to register `taskpulse-v2` with it.

> [!NOTE]
> **Vocabulary Box — The Three API Server Security Gates**
> - **Authentication (AuthN)** — Gate 1 (*"Who are you?"*): Proving an identity to `kube-apiserver`, such as a human user's certificate or a Pod's ServiceAccount **JWT** (JSON Web Token — a signed digital ID card).
> - **Authorization (AuthZ)** — Gate 2 (*"What can you touch?"*): Checking whether that verified identity has permission (via RBAC rules, covered in Part 2) to perform the requested action.
> - **Admission Control** — Gate 3 (*"Does it obey cluster rules?"*): Final gatekeeper plugins that can auto-fill missing fields (mutating) or reject unsafe/over-budget objects (validating) before saving anything to **`etcd`** (Kubernetes' central cluster database).
>
> *Need a refresher on earlier terms? Check the [Plain-English Glossary](../../docs/glossary.md).*

Everything in this module sits along one clean mental pipeline — the **three gates** every request must pass inside `kube-apiserver` before touching `etcd`:

```mermaid
flowchart LR
    REQ["API Request<br/>(User cert or Pod SA JWT)"] --> G1["1. AuthN<br/>Who are you?<br/>(ServiceAccount)"]
    G1 --> G2["2. AuthZ / RBAC<br/>What can you touch?<br/>(Role + RoleBinding)"]
    G2 --> G3["3. Admission & Quotas<br/>Does it meet fire code?<br/>(LimitRange + ResourceQuota)"]
    G3 --> ETCD[("etcd")]
```

### Spin Up Your Lab First

Initialize `ckad-m06`, confirm the worker node labels (`tier=frontend` vs `tier=backend`), and inspect the intentionally insecure example manifest:

```bash
cd ~/ckad-lab/modules/06-security-rbac-and-quotas
./setup.sh
kubectl get nodes -L tier
cat starter/taskpulse-insecure.yaml
```

Notice `ckad-lab-worker` is labeled `tier=frontend` and `ckad-lab-worker2` is labeled `tier=backend`. Let's tackle the three security gates in order, then finish with the custom `AppRelease` resource!

---

## Part 1: Namespace Fire Code — `LimitRange`, `ResourceQuota` & QoS

> [!NOTE]
> **Vocabulary Box — New Terms in Part 1**
> - **`resources.requests`** — The minimum CPU and memory guaranteed to a container; `kube-scheduler` uses this number to pick a node with enough room.
> - **`resources.limits`** — The hard ceiling a container can never cross: hit a CPU limit and the container slows down (*throttled*); hit a memory limit and the kernel kills it (`OOMKilled`, Exit `137`).
> - **QoS Class (`Guaranteed`, `Burstable`, `BestEffort`)** — *Quality of Service* priority tier Kubernetes assigns every Pod to decide who gets evicted first if a node runs low on RAM: **`Guaranteed`** (`requests == limits` on all CPU & memory → evicted *last*), **`Burstable`** (some requests/limits set, not all equal → evicted *second*), **`BestEffort`** (none set → evicted *first*).
> - **`LimitRange`** — A namespace rule that stamps default `requests` and `limits` onto any container that omits them (and can enforce per-container min/max sizes).
> - **`ResourceQuota`** — A namespace-wide budget capping the *combined total* of objects (like max Pods) and CPU/memory requests and limits across all workloads in that namespace.

Think of **Admission & Quotas** as the **building's fire code** for a namespace:
- **`requests`** are the minimum CPU/memory guaranteed to a container (used by `kube-scheduler` to pick a node with room). **`limits`** are the hard cgroup ceiling — hit your CPU limit and you get *throttled*; hit your memory limit and you get *`OOMKilled`* (Exit `137`, just like Module 05!).
- Based on requests/limits, Kubernetes assigns every Pod a **QoS class** controlling eviction order under memory pressure: **`Guaranteed`** (`requests == limits` for all CPU & memory → evicted *last*), **`Burstable`** (some requests/limits set, not all equal → evicted *second*), or **`BestEffort`** (none set → evicted *first*).
- **`LimitRange`** (mutating — auto-fills missing values — + validating) stamps default `requests` and `limits` onto any container that forgets them. **`ResourceQuota`** (validating — accepts or rejects) caps the *combined total* across the entire namespace.

> **Before You Run It — Predict!**
> Suppose you create a `ResourceQuota` capping `requests.cpu` and `limits.memory` in `ckad-m06`, and then a teammate deploys a Pod with **no `resources:` block at all**.
> **What happens (A) if there is NO `LimitRange` in `ckad-m06`, versus (B) if your `default-limits` `LimitRange` IS present?**
> Lock in your guess!

> **Exam Trap — Quota Without Defaults:**
> ```text
> ❌ ResourceQuota alone + bare Pod  ──► 403 Forbidden: must specify limits.cpu, requests.cpu...
> ✅ LimitRange + ResourceQuota + bare Pod ──► LimitRanger injects defaults first, THEN Quota validates!
> ```

### Mission 1: Enforce Namespace Governance (`default-limits` + `ns-quota`)

In namespace **`ckad-m06`**:
1. Create a **`LimitRange`** named **`default-limits`** for **`type: Container`**:
   - `defaultRequest`: `cpu: 50m`, `memory: 64Mi`
   - `default` *(default limits)*: `cpu: 200m`, `memory: 128Mi`
2. Create a **`ResourceQuota`** named **`ns-quota`** with `spec.hard`:
   - `pods: "10"`
   - `requests.cpu: "1"`
   - `requests.memory: "1Gi"`
   - `limits.cpu: "2"`
   - `limits.memory: "2Gi"`

<details>
<summary>Stuck? Open a nudge — Checking schemas & imperative quota creation</summary>

Check exact field names anytime with `kubectl explain`:
```bash
kubectl explain limitrange.spec.limits
kubectl explain resourcequota.spec.hard
```
Generate `ns-quota` imperatively in one command:
```bash
kubectl -n ckad-m06 create quota ns-quota \
  --hard=pods=10,requests.cpu=1,requests.memory=1Gi,limits.cpu=2,limits.memory=2Gi \
  --dry-run=client -o yaml
```
</details>

#### Watch What's Happening Under the Hood

```bash
kubectl -n ckad-m06 describe limitrange default-limits
kubectl -n ckad-m06 describe resourcequota ns-quota
```

Everything in `ns-quota` currently reads `0` used. Keep an eye on it — you'll watch it tick up automatically when you deploy `taskpulse-secure` in Part 3.

---

## Part 2: AuthN & AuthZ — Who Are You and What Can You Touch?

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

When a Pod talks to the Kubernetes API, it proves its identity (**AuthN**) using a projected JWT token from its **`ServiceAccount`** (mounted at `/var/run/secrets/kubernetes.io/serviceaccount/token`). Then **RBAC (AuthZ)** checks whether any binding grants that identity the requested `(apiGroup, resource, verb)`. RBAC is **deny-by-default** and **purely additive** — there are no "deny" rules.

```text
  Subject (Who)                  Binding (Connects)             Role (Permissions)
┌────────────────────┐      ┌──────────────────────────┐      ┌───────────────────────────┐
│ ServiceAccount:    │◀─────│ RoleBinding:             │─────▶│ Role: pod-viewer          │
│ taskpulse-sa       │      │ taskpulse-sa-viewer      │      │ apiGroups: [""]           │
│ (ns: ckad-m06)     │      │ (ns: ckad-m06)           │      │ resources: ["pods"]       │
└────────────────────┘      └──────────────────────────┘      │ verbs: [get, list, watch] │
                                                              └───────────────────────────┘
```

Keep the scope distinction crisp: a **`Role`** defines permissions inside one namespace; a **`ClusterRole`** works cluster-wide (or as a reusable template). A **`RoleBinding`** grants permissions *only inside its own namespace* (even when pointing at a `ClusterRole`!), whereas a **`ClusterRoleBinding`** grants them everywhere.

> **Exam Trap — The Core API Group Name:**
> ```yaml
> # ❌ Broken: There is NO apiGroup called "core" — core objects fail silently or won't match!
> rules:
>   - apiGroups: ["core"]
>     resources: ["pods"]
>     verbs: ["get", "list", "watch"]
>
> # ✅ Fixed: Core resources (pods, services, secrets, configmaps) use the empty string ""
> #    (while deployments live in "apps")
> rules:
>   - apiGroups: [""]
>     resources: ["pods"]
>     verbs: ["get", "list", "watch"]
> ```

And never guess whether your RBAC actually works — test it directly with Kubernetes' built-in lie detector:
`kubectl auth can-i <verb> <resource> --as=system:serviceaccount:<namespace>:<sa-name> -n <namespace>`

### Mission 2: Wire Up Least-Privilege RBAC

In namespace **`ckad-m06`**:
1. Create **`ServiceAccount`** named **`taskpulse-sa`**.
2. Create **`Role`** named **`pod-viewer`** granting **ONLY** verbs **`get`**, **`list`**, **`watch`** on resource **`pods`** in the core API group (`""`).
3. Create **`RoleBinding`** named **`taskpulse-sa-viewer`** binding Role **`pod-viewer`** to ServiceAccount **`taskpulse-sa`** (in `ckad-m06`).
4. Prove least-privilege with `kubectl auth can-i`:
   - `get pods`, `list pods`, `watch pods` → **`yes`**
   - `delete pods`, `get secrets` → **`no`**

<details>
<summary>Stuck? Open a nudge — Three imperative RBAC commands (CKAD speed gold!)</summary>

```bash
kubectl -n ckad-m06 create sa taskpulse-sa
kubectl -n ckad-m06 create role pod-viewer --verb=get,list,watch --resource=pods
kubectl -n ckad-m06 create rolebinding taskpulse-sa-viewer \
  --role=pod-viewer --serviceaccount=ckad-m06:taskpulse-sa
```
</details>

#### Watch What's Happening Under the Hood

```bash
SA="system:serviceaccount:ckad-m06:taskpulse-sa"
kubectl auth can-i get pods    --as="$SA" -n ckad-m06   # yes
kubectl auth can-i list pods   --as="$SA" -n ckad-m06   # yes
kubectl auth can-i watch pods  --as="$SA" -n ckad-m06   # yes
kubectl auth can-i delete pods --as="$SA" -n ckad-m06   # no
kubectl auth can-i get secrets --as="$SA" -n ckad-m06   # no
```

---

## Part 3: Locked-Down Badges, Read-Only Desks & Node Placement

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

Containers share the host Linux kernel, so running as `root` with a writable filesystem turns any app bug into a disaster. Think of **`securityContext`** as giving a contractor a **locked-down non-admin badge** (`runAsNonRoot: true`, `runAsUser: 1000`, `allowPrivilegeEscalation: false`, `capabilities.drop: ["ALL"]`) and a **read-only desk** (`readOnlyRootFilesystem: true`) — plus **one approved locking inbox** (`emptyDir` mounted at `/data` with `fsGroup: 1000`) so they can still save TaskPulse tasks without touching the OS.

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

### Steering Pods to Specific Nodes (`nodeAffinity` vs `taints` & `tolerations`)

- **`nodeAffinity`** *attracts* Pods to nodes matching label expressions (`In`, `NotIn`, `Exists`...). **`requiredDuringSchedulingIgnoredDuringExecution`** is a hard rule (Pod stays `Pending` if no node matches); **`preferred...`** is a soft weighted preference.
- **`taints` & `tolerations`** work in the opposite direction: a taint on a node *repels* Pods unless they declare a matching toleration. **Watch the classic CKAD trap:** a toleration only *permits* a Pod onto a tainted node — it does **not** force it there! To dedicate a node exclusively, combine Taint + Toleration *with* `nodeAffinity`. *(We keep our shared kind workers untainted so other labs aren't disrupted, and practice real scheduling via `nodeAffinity` onto `tier=backend`.)*

> **Before You Run It — Predict!**
> Suppose you enable `readOnlyRootFilesystem: true` on `taskpulse-api:2.0` **without** mounting an `emptyDir` at `/data` (or without `fsGroup: 1000`).
> **Will the Pod fail immediately at startup, or only when a user sends `POST /tasks`? Why?**
> Think about what `taskpulse-api` writes and when!

### Mission 3: Harden & Schedule `taskpulse-secure`

Compare against the flaws in `starter/taskpulse-insecure.yaml`, then create Deployment **`taskpulse-secure`** in namespace **`ckad-m06`**:
- **`1`** replica
- Image: **`taskpulse-api:2.0`** (`imagePullPolicy: IfNotPresent`), container port **`8080`**
- **`serviceAccountName: taskpulse-sa`**
- **Pod-level `securityContext`**:
  - `runAsNonRoot: true`
  - `runAsUser: 1000`
  - `fsGroup: 1000`
- **Container-level `securityContext`**:
  - `allowPrivilegeEscalation: false`
  - `readOnlyRootFilesystem: true`
  - `capabilities.drop: ["ALL"]`
- **Explicit `resources`**:
  - `requests`: `cpu: 50m`, `memory: 64Mi`
  - `limits`: `cpu: 200m`, `memory: 128Mi`
- **Writable volume**: Mount an **`emptyDir`** volume at **`/data`** (so `/data/tasks.json` is writable while `/` stays strictly read-only!).
- **Scheduling (`nodeAffinity`)**: Add a **`requiredDuringSchedulingIgnoredDuringExecution`** `nodeAffinity` rule matching label **`tier`** `In` **`["backend"]`**.

<details>
<summary>Stuck? Open a nudge — Checking exact affinity & securityContext paths</summary>

```bash
kubectl explain deployment.spec.template.spec.securityContext
kubectl explain deployment.spec.template.spec.containers.securityContext
kubectl explain deployment.spec.template.spec.affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution
```
Start from `starter/taskpulse-insecure.yaml` (changing the name to `taskpulse-secure` and labels/selector to match) and layer in each hardened field one by one.
</details>

#### Watch What's Happening Under the Hood

Prove every single security control live — node placement, UID `1000`, read-only `/`, writable `/data`, and updated namespace quota:

```bash
# Confirm it landed on ckad-lab-worker2 (tier=backend) and runs as UID 1000:
kubectl -n ckad-m06 get pods -o wide
kubectl -n ckad-m06 exec deploy/taskpulse-secure -- id

# Writing to / MUST FAIL ("Read-only file system"):
kubectl -n ckad-m06 exec deploy/taskpulse-secure -- touch /test-ro

# Writing via POST /tasks into /data MUST SUCCEED (HTTP 201):
kubectl -n ckad-m06 exec deploy/taskpulse-secure -- python3 -c "
import urllib.request, json
req = urllib.request.Request(
    'http://127.0.0.1:8080/tasks',
    data=json.dumps({'title': 'Hardened Pod works!'}).encode(),
    headers={'Content-Type': 'application/json'}
)
print(urllib.request.urlopen(req).status, urllib.request.urlopen('http://127.0.0.1:8080/tasks').read().decode())
"

# Watch ns-quota reflect your exact requests & limits (QoS: Burstable!):
kubectl -n ckad-m06 describe resourcequota ns-quota
```

> **Wait — why did `taskpulse-api:2.0` boot fine even if `/data` wasn't writable, then crash on `POST /tasks`?**
> Starting the Python server only reads code from `/app`. It isn't until a user sends `POST /tasks` that the app tries to write `/data/tasks.json` — which is why read-only rootfs bugs love hiding until production unless you mount an `emptyDir` (or PVC) with `fsGroup: 1000` and actually test a write!

---

## Part 4: Teaching Kubernetes a Brand-New Noun — CRDs (`AppRelease`)

> [!NOTE]
> **Vocabulary Box — New Terms in Part 4**
> - **CRD (Custom Resource Definition)** — An extension blueprint that teaches `kube-apiserver` a brand-new object type (like `AppRelease`) plus a validation schema (OpenAPI v3) so `kubectl` handles it like a native object.
> - **Custom Resource (CR)** — An actual instance of a CRD you create in the cluster (for example, your `AppRelease` object named `taskpulse-v2`).
> - **Operator** — A CRD paired with a custom controller running in the cluster that continuously watches Custom Resources and automates real operations (like database backups or app releases) to match their desired state.
> - **`kubectl explain`** — Prints live, field-by-field documentation for any built-in object or installed CRD straight from the API server (e.g., `kubectl explain apprelease.spec`).

A **CustomResourceDefinition (`CRD`)** teaches Kubernetes a brand-new noun (`AppRelease`) plus a strict grammar checker (an OpenAPI v3 schema) so `kubectl get`, `describe`, and `explain` treat it like a native object. Pair a CRD with a custom controller watching and reconciling it, and you have an **Operator**.

For the CKAD exam, you never write Go operators — you just **discover installed CRDs fast** and create valid Custom Resources using `kubectl api-resources` and `kubectl explain`.

### Mission 4: Discover & Create `AppRelease` `taskpulse-v2`

1. Discover the custom resource under API group **`taskpulse.io`** and inspect its fields with `kubectl explain apprelease.spec` (check `starter/apprelease-todo.yaml` if you want a skeleton).
2. Create an **`AppRelease`** (`apiVersion: taskpulse.io/v1alpha1`) named **`taskpulse-v2`** in namespace **`ckad-m06`** with:
   - `spec.appName`: **`taskpulse-api`**
   - `spec.version`: **`"2.0.0"`**
   - `spec.replicas`: **`3`**
   - `spec.channel`: **`stable`**

<details>
<summary>Stuck? Open a nudge — Discovering CRD apiVersion, shortnames & schema</summary>

```bash
kubectl get crd
kubectl api-resources --api-group=taskpulse.io
kubectl explain apprelease.spec
```
Look at the `APIVERSION` (`taskpulse.io/v1alpha1`) and `SHORTNAMES` (`ar`), fill in `starter/apprelease-todo.yaml` (or a new file), and `kubectl apply -f ...`.
</details>

#### Watch What's Happening Under the Hood

```bash
kubectl -n ckad-m06 get ar
kubectl -n ckad-m06 describe apprelease taskpulse-v2
```

Notice the custom `APP`, `VERSION`, `REPLICAS`, and `CHANNEL` columns when you run `kubectl get ar` — those come straight from the CRD's `additionalPrinterColumns`, while its OpenAPI schema automatically rejects bad values (like `replicas: 99` or an unknown channel) right at the API server.

---

## Verify & Lock It In

Run the automated verifier to test your Quota, LimitRange, RBAC rules, hardened Pod runtime behavior, backend scheduling, and `AppRelease` object:

```bash
./verify.sh
```

Once every check passes, review [`solution/solution.md`](solution/solution.md) to compare approaches.

### Teach It Back (Quick Active Recall)

<details>
<summary>1. You add a <code>ResourceQuota</code> capping <code>requests.cpu</code> in a namespace that has NO <code>LimitRange</code>. What happens when someone submits a bare Pod with no <code>resources:</code> block?</summary>

The API server **rejects the Pod** during admission control (`403 Forbidden`), because every container must declare CPU requests to be counted against the quota. Adding a `LimitRange` fixes this by stamping defaults onto bare Pods before quota validation runs.
</details>

<details>
<summary>2. Why did <code>taskpulse-secure</code> need BOTH an <code>emptyDir</code> at <code>/data</code> AND <code>fsGroup: 1000</code>?</summary>

`readOnlyRootFilesystem: true` blocks all writes to `/`, so the app needs an explicit writable mount at `/data` to save `tasks.json`. Meanwhile, `fsGroup: 1000` sets group ownership and write permissions on that mounted volume so the non-root UID `1000` process can actually write to it.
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
