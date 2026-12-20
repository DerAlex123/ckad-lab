# Module 02 — Configuration, Secrets & Persistent Storage

*CKAD Focus: Domain 3 (Config, Secrets & SecurityContext, 25%) + Domain 1 (Ephemeral & Persistent Volumes, 20%).*
*Need a quick term lookup anytime? Keep the [Plain-English Glossary](../../docs/glossary.md) open in another tab.*

---

## The Problem Today

In Module 01, `taskpulse-api:1.0` ran nicely in Kubernetes — except three things make it completely unready for staging or production:

1. Its environment is stuck on `"development"` and its greeting says `"Welcome to TaskPulse"`. Rebuilding a brand-new Docker image just to tweak a greeting or switch from dev to staging would be a nightmare.
2. It needs an `API_TOKEN` credential — and baking secrets into Dockerfiles or Git repos is a classic security disaster.
3. Remember our "glass-top notebook" from Module 00? Everything `server.py` saves to `/data/tasks.json` lives on the container's erasable scratch layer. If the Pod crashes or gets replaced, **every single user task vanishes**.

### The 10-Second Mental Model

> [!NOTE]
> **Vocabulary Box — Quick Terms Used Below**
> - **RBAC (Role-Based Access Control)** — Kubernetes's permission system that decides *who* (which user or app) is allowed to read or edit specific objects like Secrets.
> - **`tmpfs`** — A temporary Linux filesystem stored purely in RAM instead of on disk, so mounted Secret files disappear immediately when the Pod stops.
> - *(We unpack **ConfigMap**, **Secret**, **PVC/PV**, and **`fsGroup`** in detail in the Vocabulary Box at the start of each Part below!)*

Today we plug three separate attachments into the **exact same `taskpulse-api:1.0` image** (zero code edits, zero rebuilds!):

- **ConfigMap** = a **settings card** slipped under the apartment door (non-sensitive settings or config files — injected as env vars or mounted files).
- **Secret** = a **folded envelope** for sensitive values like tokens or TLS certs (stored in a separate object so RBAC can lock down who's allowed to read it, and mounted only in RAM `tmpfs` if mounted as a file).
- **PVC (PersistentVolumeClaim)** = an **external USB hard drive** plugged into `/data`. Even if you throw the whole laptop (Pod) in the trash and buy a new one, plug that same drive in and all your files are still sitting there.

```text
  [ ConfigMap: taskpulse-config ]         (APP_ENV env + message.txt file)
                 │
                 ▼
  [ Secret ] ──▶ [ Pod: taskpulse-api (UID 1000, fsGroup: 1000) ] ◀──▶ [ PVC -> Dynamic PV ]
  (API_TOKEN)                                                           mounted at /data
                                                                        (survives Pod death!)
```

> **Initialize your workspace** (`ckad-m02` namespace):
> ```bash
> cd ~/ckad-lab/modules/02-config-secrets-storage
> ./setup.sh
> ```
> Take a quick look at what [../../app/api/server.py](../../app/api/server.py) already knows how to read: `APP_ENV`, `/etc/taskpulse/message.txt`, `API_TOKEN`, and `/data/tasks.json`. All we have to do is wire them in!

---

## Part 1: ConfigMaps — One Settings Card, Two Ways to Consume It

> [!NOTE]
> **Vocabulary Box — ConfigMaps & How Pods Read Them**
> - **ConfigMap** — A Kubernetes object stored in `etcd` that holds non-sensitive settings (`key: value` pairs or whole config files) separately from your container image.
> - **`--from-literal` vs. `--from-file`** — Flags for `kubectl create configmap`: `--from-literal=KEY=VAL` types a value straight on the command line, while `--from-file=path/to/file` loads the contents of a local file into the ConfigMap.
> - **`configMapKeyRef` (Env Var Injection)** — Pulls a single ConfigMap key into a container environment variable (or use `envFrom.configMapRef` for all keys at once). Env vars are frozen at startup and need a Pod restart to pick up edits.
> - **Volume Mount (File Projection)** — Mounts a ConfigMap as real files inside a container directory (one file per key). Unlike env vars, `kubelet` automatically syncs updates into the running Pod unless you mount a single file via **`subPath`**.

A **ConfigMap** holds non-sensitive key-value pairs in `etcd`. Notice something neat: a *single* ConfigMap can hold both tiny settings (`APP_ENV=staging`) and whole text/config files (`message.txt=Hello...`).

Later, your Pod chooses how to consume each key:
- **As an environment variable** (`configMapKeyRef` for one key, or `envFrom.configMapRef` for all keys). Simple, *but static*: if you edit the ConfigMap later, an already-running process won't see the change until the Pod restarts.
- **As a mounted file** (`volumes[].configMap` + `volumeMounts`). Each key becomes a filename inside the directory — and kubelet **live-syncs updates** into the running container (~1 minute) as long as you don't use `subPath`!

### Mission 1: Create ConfigMap `taskpulse-config`

Create a ConfigMap in namespace **`ckad-m02`**:
- **Name:** `taskpulse-config`
- **Keys:**
  - `APP_ENV` = `staging`
  - `message.txt` = `Hello from CKAD ConfigMap!`

<details>
<summary>Stuck? Open a nudge</summary>

Check `kubectl create configmap --help`. You can pass `--from-literal` twice in one command:
`kubectl -n ckad-m02 create configmap taskpulse-config --from-literal=APP_ENV=staging --from-literal='message.txt=Hello from CKAD ConfigMap!'`
*(Use single quotes around the exclamation mark `!` so bash doesn't try history expansion!)*

</details>

#### Watch What's Happening Under the Hood

```bash
kubectl -n ckad-m02 describe configmap taskpulse-config
```

You should see both `APP_ENV` and `message.txt` stored cleanly under `Data`.

---

## Part 2: Secrets — Base64 Is Folding Paper, Not Encryption

> [!NOTE]
> **Vocabulary Box — Secrets & Base64**
> - **Secret** — A Kubernetes object dedicated to sensitive values (API tokens, passwords, TLS certificates) so cluster RBAC can restrict access separately from ordinary ConfigMaps.
> - **`Opaque` (`generic`)** — The default Secret type for arbitrary key-value pairs (other common CKAD types are `kubernetes.io/tls` for HTTPS certs and `kubernetes.io/dockerconfigjson` for private registry credentials).
> - **Base64 Encoding (vs. Encryption)** — A reversible text format (`base64 -d` decodes it instantly) used so binary or multi-line values fit cleanly in YAML. It is **not** encryption — real security comes from RBAC and `etcd` encryption at rest.
> - **`secretKeyRef`** — The Pod YAML field that injects one specific key from a Secret into a container environment variable (the Secret counterpart to `configMapKeyRef`).
> - **`stringData` vs. `data`** — In Secret YAML, `data:` requires already-base64-encoded values, whereas `stringData:` accepts plain text and lets Kubernetes base64-encode it for you.

A **Secret** looks almost identical to a ConfigMap — you'll see three main types on CKAD: `Opaque` (generic key-value pairs, the default), `kubernetes.io/tls` (`tls.crt` + `tls.key`), and `kubernetes.io/dockerconfigjson` (private registry logins).

> **Wait — why does `kubectl get secret -o yaml` show scrambled characters like `Y2thZC...`? Is Kubernetes encrypting my token?**
> Nope! That's just **base64 encoding**, which anyone can reverse in 1 second with `base64 -d`. Think of base64 as folding a note in half so it doesn't accidentally get printed raw. Real security comes from **RBAC** (locking down who can `get secrets`), **etcd encryption at rest**, and never baking secrets into container images. *(Pro tip: when writing Secret YAML by hand, use `stringData:` instead of `data:` and let Kubernetes base64-encode it for you!)*

### Mission 2: Create Secret `taskpulse-secret`

Create an **`Opaque`** (`generic`) Secret in namespace **`ckad-m02`**:
- **Name:** `taskpulse-secret`
- **Type:** `Opaque`
- **Key:** `api-token` = `ckad-super-token-2026`

<details>
<summary>Stuck? Open a nudge</summary>

Check `kubectl create secret generic --help`. Imperative creation base64-encodes automatically:
`kubectl -n ckad-m02 create secret generic taskpulse-secret --from-literal=api-token=ckad-super-token-2026`

</details>

#### Watch What's Happening Under the Hood

Prove to yourself that base64 is just encoding, not encryption:

```bash
kubectl -n ckad-m02 get secret taskpulse-secret -o yaml
kubectl -n ckad-m02 get secret taskpulse-secret -o jsonpath='{.data.api-token}' | base64 -d; echo
```

You should see `type: Opaque` and your decoded token `ckad-super-token-2026` printed right back.

---

## Part 3: Persistent Storage (`StorageClass`, `PV`, `PVC`)

> [!NOTE]
> **Vocabulary Box — Ephemeral & Persistent Storage**
> - **Ephemeral vs. Persistent Storage** — *Ephemeral* storage disappears forever when its Pod is deleted; *persistent* storage lives independently outside the Pod so your files survive crashes and replacements.
> - **`emptyDir`** — A temporary (ephemeral) empty folder created when a Pod starts, shared across containers inside that Pod, and erased when the Pod is deleted.
> - **PersistentVolume (PV)** — A cluster-wide object representing an actual piece of durable disk (with capacity, access mode, and a **`reclaimPolicy`**: `Delete` wipes the disk when released, `Retain` keeps the data).
> - **PersistentVolumeClaim (PVC)** — A namespace-scoped request ("ticket") written by a developer asking Kubernetes for durable storage of a chosen size (e.g., `100Mi`) and access mode.
> - **`StorageClass`** — A cluster-wide storage profile (like `standard` in `kind` or `gp3` on AWS) whose **provisioner** automatically creates a matching PV on demand whenever a PVC asks for one.
> - **`AccessModes` (`ReadWriteOnce` / RWO)** — Rules for how nodes may mount a volume: `ReadWriteOnce` (`RWO`, read/write by one node), `ReadOnlyMany` (`ROX`, read-only by many nodes), `ReadWriteMany` (`RWX`, read/write by many nodes), or `ReadWriteOncePod` (`RWOP`, one Pod only).
> - **`WaitForFirstConsumer`** — A `StorageClass` binding mode that holds off creating and attaching the PV until a Pod actually mounts the PVC, ensuring the disk is created on the exact worker node where the Pod lands.

When you need storage that outlives a Pod, Kubernetes splits the job cleanly into three layers (unlike `emptyDir`, which is just Pod-scoped scratch space that dies with the Pod):

1. **`StorageClass`** *(cluster-scoped)* — A storage "menu option" (like `standard` here in `kind`, or `gp3` on AWS) wired to a provisioner that creates disks automatically on demand.
2. **`PersistentVolume` (PV)** *(cluster-scoped)* — The actual piece of disk (with capacity, access mode, and `reclaimPolicy: Delete` or `Retain`).
3. **`PersistentVolumeClaim` (PVC)** *(namespaced)* — Your developer "ticket" requesting a size (`100Mi`) and an **access mode**: `ReadWriteOnce` (`RWO`, one node), `ReadOnlyMany` (`ROX`), `ReadWriteMany` (`RWX`, many nodes like NFS), or `ReadWriteOncePod` (`RWOP`, one Pod only).

Before creating your PVC, peek at our cluster's StorageClass:
```bash
kubectl get storageclass
kubectl describe storageclass standard
```
Notice `VolumeBindingMode: WaitForFirstConsumer`!

> **Before You Run It — Predict!**
> You are about to create `taskpulse-data-pvc` *before* creating any Pod. Right after `kubectl apply`, will `kubectl -n ckad-m02 get pvc` show `Bound` or `Pending`? Think about what `WaitForFirstConsumer` means!

### Mission 3: Create PersistentVolumeClaim `taskpulse-data-pvc`

Create a PVC in namespace **`ckad-m02`** (start from `starter/pvc.yaml.starter`):
- **Name:** `taskpulse-data-pvc`
- **Access Mode:** `ReadWriteOnce`
- **Storage Request:** `100Mi`
- **StorageClass:** omit `storageClassName` (or set `standard`) to use the cluster's default `standard` StorageClass

<details>
<summary>Stuck? Open a nudge</summary>

Check `kubectl explain pvc.spec` and `kubectl explain pvc.spec.resources`. Under `spec:`, you need `accessModes: [ReadWriteOnce]` and `resources.requests.storage: 100Mi`.

</details>

#### Watch What's Happening Under the Hood

```bash
kubectl -n ckad-m02 get pvc
kubectl -n ckad-m02 describe pvc taskpulse-data-pvc
```

Was your prediction right? It sits in **`Pending`** with the event `waiting for first consumer to be created before binding`! Why? Because `standard` creates a directory on a specific worker node — Kubernetes smartly waits to see *which* worker node your Pod lands on before provisioning the disk there.

---

## Part 4: Wiring Everything Into `taskpulse-api` (and the `fsGroup` Trap!)

> [!NOTE]
> **Vocabulary Box — Mounting Volumes & Fixing Non-Root Permissions**
> - **`volumes` vs. `volumeMounts`** — A two-step link in Pod YAML: `spec.volumes` declares *what* storage source to attach to the Pod (a PVC, ConfigMap, or `emptyDir`) under a nickname; `spec.containers[].volumeMounts` plugs that nickname into a specific folder path (`mountPath`, like `/data`) inside a container.
> - **`securityContext.fsGroup`** — A Pod-level setting telling `kubelet` to change group ownership (`chgrp`) and enable group-write + `setgid` (`g+ws`) on mounted volumes before your container starts, so non-root UIDs (like `1000`) can write files there.
> - **`Pending` vs. `Bound` (PVC Status)** — `Pending` means the PVC has no PV attached yet (for example, waiting for a Pod under `WaitForFirstConsumer`); `Bound` means a PV is provisioned and actively linked to that PVC.

Now let's connect our ConfigMap, Secret, and PVC to `taskpulse-api:1.0`. Before you write the YAML, meet one of the most realistic Linux + Kubernetes bugs you will ever hit in production — and on CKAD:

Remember in Module 00 we made `taskpulse-api:1.0` run as non-root **UID `1000`**? When `kind` creates a fresh host directory for your PVC and mounts it on top of `/data`, that brand-new host directory is owned by **`root:root` (`0755`)** — completely covering up the `1000:1000` `/data` folder we baked into the image!

If you mount that PVC without fixing permissions, `POST /tasks` explodes with `Permission denied: '/data/tasks.json'`.

```yaml
❌ Broken — mounted /data is root:root (0755), so UID 1000 cannot write!
# (or putting fsGroup inside spec.containers[].securityContext — invalid field!)

✅ Fixed — Pod-level securityContext tells kubelet to chgrp 1000 + g+ws on /data before start
spec:
  securityContext:
    fsGroup: 1000
```

> **Wait — why does `fsGroup` live under *Pod-level* `spec.securityContext` instead of *container-level* `spec.containers[].securityContext`?**
> Because volumes belong to the **Pod** (the shared kitchen!) and can be mounted by multiple containers. Setting `fsGroup: 1000` at the Pod level tells kubelet to set group ownership on the mounted volumes once for everyone in the Pod.

### Mission 4: Deploy `taskpulse-api` Wired to ConfigMap, Secret & PVC

Create Pod **`taskpulse-api`** in namespace **`ckad-m02`** (start from `starter/pod.yaml.starter`):
- **Pod name:** `taskpulse-api`, **Container name:** `api`
- **Image:** `taskpulse-api:1.0` (`imagePullPolicy: IfNotPresent`), containerPort `8080`
- **Pod-level SecurityContext:** `spec.securityContext.fsGroup: 1000`
- **Environment variables:**
  1. `APP_ENV` from ConfigMap `taskpulse-config`, key `APP_ENV` (`configMapKeyRef`)
  2. `API_TOKEN` from Secret `taskpulse-secret`, key `api-token` (`secretKeyRef`)
- **Volume mounts:**
  1. ConfigMap `taskpulse-config` (projecting key `message.txt`) mounted at `/etc/taskpulse` so the app reads `/etc/taskpulse/message.txt`
  2. PVC `taskpulse-data-pvc` mounted at `/data`

<details>
<summary>Stuck? Open a nudge</summary>

- Confirm exact YAML paths with:
  - `kubectl explain pod.spec.containers.env.valueFrom` (`configMapKeyRef` and `secretKeyRef`, each with `name:` and `key:`)
  - `kubectl explain pod.spec.volumes.configMap` (`name: taskpulse-config`, plus optional `items: [{key: message.txt, path: message.txt}]` so only `message.txt` appears in `/etc/taskpulse/`)
  - `kubectl explain pod.spec.volumes.persistentVolumeClaim` (`claimName: taskpulse-data-pvc`)
- Double-check `fsGroup: 1000` is under `spec.securityContext`, NOT inside `spec.containers[0]`.

</details>

#### Watch What's Happening Under the Hood

Watch the PVC flip from `Pending` to `Bound`, check Linux permissions on `/data`, and test both live endpoints:

```bash
# PVC is now Bound and a dynamic PV appeared!
kubectl -n ckad-m02 get pvc,pv

# Check permissions on /data and the mounted ConfigMap file
kubectl -n ckad-m02 exec taskpulse-api -- ls -ld /data
kubectl -n ckad-m02 exec taskpulse-api -- cat /etc/taskpulse/message.txt; echo

# Hit the live HTTP endpoints
kubectl -n ckad-m02 exec taskpulse-api -- \
  python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/').read().decode())"

kubectl -n ckad-m02 exec taskpulse-api -- \
  python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/secret-check').read().decode())"
```

Look closely at `ls -ld /data`: you'll see `drwxrwsr-x` with group `1000` (`appuser`) — that `s` (`setgid`) and `w` is kubelet's `fsGroup: 1000` magic! And `/` now returns `"environment": "staging"` + `"message": "Hello from CKAD ConfigMap!"`, while `/secret-check` returns `{"configured": true, "source": "env", "length": 21}`.

---

## Part 5: Prove Your Data Actually Persists

Let's test writing real data to `/data/tasks.json` through the HTTP API.

> **Before You Run It — Predict!**
> After you `POST` a task to `/tasks` below, imagine you completely **delete** the `taskpulse-api` Pod and recreate it from your YAML (still pointing to `taskpulse-data-pvc`). Will `"Persist via PVC"` still be there when you call `GET /tasks`? *(Bonus: after you finish Mission 5, feel free to actually delete and recreate the Pod to witness it yourself!)*

### Mission 5: Persist a Task via `POST /tasks` and Inspect `/data/tasks.json`

Send a `POST /tasks` request with JSON body `{"title": "Persist via PVC"}` to `taskpulse-api`, then query `GET /tasks` and inspect `/data/tasks.json` inside the container:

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

kubectl -n ckad-m02 exec taskpulse-api -- \
  python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/tasks').read().decode())"

kubectl -n ckad-m02 exec taskpulse-api -- cat /data/tasks.json
```

HTTP 201 and a clean JSON task saved right on disk — zero permission errors!

---

## Verify & Lock It In

Run the automated verifier (it checks the ConfigMap, Secret, Bound PVC, live `/` and `/secret-check` responses, and performs a live `POST /tasks` + `GET /tasks` write test):

```bash
cd ~/ckad-lab/modules/02-config-secrets-storage
./verify.sh
```

Once everything is green, compare your manifests with [solution/solution.md](solution/solution.md).

### Teach It Back (Quick Active Recall)

1. **You update `APP_ENV` and `message.txt` inside `taskpulse-config` while `taskpulse-api` is already running. Two minutes later, you curl `/`. Which of the two changes shows up automatically, and which one still shows the old value?**
   <details><summary>Check your explanation</summary>
   <code>message.txt</code> updates automatically because it is mounted as a ConfigMap volume (without <code>subPath</code>), which kubelet periodically re-syncs. <code>APP_ENV</code> still shows the old value because environment variables are frozen when a Linux process starts — you must recreate the Pod to pick up env changes.
   </details>

2. **A colleague creates a PVC and immediately panics because `kubectl get pvc` stays stuck on `Pending`. You run `kubectl describe sc standard` and see `WaitForFirstConsumer`. How do you calm them down in one sentence?**
   <details><summary>Check your explanation</summary>
   <code>WaitForFirstConsumer</code> intentionally holds off provisioning and binding the PV until a Pod actually mounts the PVC, so Kubernetes can create the disk on the exact node where the Pod is scheduled.
   </details>

3. **Your non-root container (UID `1000`) crashes with `Permission denied` when writing to a freshly mounted PVC at `/data`. What single Pod-level field fixes this, and what does kubelet do under the hood?**
   <details><summary>Check your explanation</summary>
   Add <code>fsGroup: 1000</code> under Pod-level <code>spec.securityContext</code>. Before starting the container, kubelet changes the mounted volume's group ownership to GID <code>1000</code> and sets group-write (<code>g+ws</code>) permissions so UID 1000 can write to it.
   </details>

**Up next →** Right now every Pod only runs one container at a time. In **Module 03**, we team up multiple containers inside the same apartment (**Init Containers** & **Native Sidecars**) and introduce **DaemonSets**, **Jobs**, and **CronJobs**.
