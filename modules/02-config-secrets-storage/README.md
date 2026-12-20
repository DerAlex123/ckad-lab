# Module 02 — Configuration, Secrets & Persistent Storage

> ⏱ **Estimated Duration:** ~2h *(reading + hands-on lab + verification)*

*CKAD Focus: Domain 3 (Config, Secrets & SecurityContext, 25%) + Domain 1 (Ephemeral & Persistent Volumes, 20%).*
*Need a quick term lookup anytime? Keep the [Plain-English Glossary](../../docs/glossary.md) open in another tab.*

> [!TIP]
> **How to get the most out of this module:** Today we plug three external building blocks (**ConfigMap**, **Secret**, and **PersistentVolumeClaim**) into the *exact same* `taskpulse-api:1.0` image from Module 00 — with zero Python edits and zero Docker rebuilds. Every section gives you full theory, a complete line-by-line worked example, and a step-by-step walkthrough.

---

## The Problem Today *(~10 min)*

In Module 01, `taskpulse-api:1.0` started cleanly inside Kubernetes — except three huge gaps make it unready for staging or production:

1. **Hardcoded defaults:** Its environment is stuck on `"development"` and its greeting says `"Welcome to TaskPulse"`. Rebuilding a brand-new Docker image every time you want to change a greeting or deploy the same code to `staging` vs. `production` would be a nightmare.
2. **No safe place for credentials:** It needs an `API_TOKEN` secret. Baking passwords or API tokens into Dockerfiles or Git repositories is one of the fastest ways to leak credentials.
3. **Ephemeral disk:** Remember the "glass-top notebook" (`overlay2` writable layer) from Module 00? Right now, anything `server.py` writes to `/data/tasks.json` lives on the container's temporary scratch sheet. The moment the Pod crashes or gets replaced, **every single user task vanishes forever**.

### How Kubernetes Solves All Three (From First Principles)

> [!NOTE]
> **Vocabulary Box — High-Level Concepts**
> - **Decoupling Config from Code** — The core cloud-native rule ("build one image once, run it anywhere"): keep your container image generic, and inject environment-specific settings, credentials, and storage at runtime.
> - **RBAC (Role-Based Access Control)** — Kubernetes's built-in permission system controlling *who* (which users or apps) may read or edit sensitive objects like Secrets.
> - **`tmpfs`** — A Linux filesystem stored purely in RAM rather than on disk. When Kubernetes mounts a Secret as a file into a container, it uses `tmpfs` so sensitive data never touches the node's hard drive and vanishes immediately when the Pod stops.
> - *(We unpack **ConfigMap**, **Secret**, **PVC/PV/StorageClass**, and **`fsGroup`** in detail in each Part below!)*

Think of today's three attachments plugged into the **same `taskpulse-api:1.0` container**:

- **ConfigMap** = a **settings card** slipped under the apartment door (non-sensitive settings or config files — injected as Linux environment variables or mounted read-only files).
- **Secret** = a **sealed envelope** for sensitive values like tokens, passwords, or TLS certificates (stored as a separate API object so RBAC can lock down who is allowed to read it).
- **PVC (PersistentVolumeClaim)** = an **external USB hard drive** plugged into `/data`. Even if you destroy the Pod and launch a brand-new Pod tomorrow, plugging in that same PVC brings all your files right back.

```text
  [ ConfigMap: taskpulse-config ]         (APP_ENV env var + message.txt file)
                 │
                 ▼
  [ Secret ] ──▶ [ Pod: taskpulse-api (UID 1000, fsGroup: 1000) ] ◀──▶ [ PVC -> Dynamic PV ]
  (API_TOKEN)                                                           mounted at /data
                                                                        (survives Pod death!)
```

### Initialize Your Module 02 Workspace

Run `./setup.sh` to create a fresh **`ckad-m02`** namespace and confirm your Module 00 images are ready:

```bash
cd ~/ckad-lab/modules/02-config-secrets-storage
./setup.sh
```

Take a quick look at what our [`../../app/api/server.py`](../../app/api/server.py) code already knows how to read (lines 27–32):
- `APP_ENV` environment variable (defaults to `"development"`).
- `/etc/taskpulse/message.txt` file (defaults to `"Welcome to TaskPulse"` if the file doesn't exist).
- `API_TOKEN` environment variable (checked by `GET /secret-check`).
- `/data/tasks.json` file (reads/writes tasks for `GET /tasks` and `POST /tasks`).

The app is already waiting for all four — let's wire them up one by one!

---

## Part 1: ConfigMaps — One Settings Card, Two Ways to Consume It *(~20 min)*

> [!NOTE]
> **Vocabulary Box — ConfigMaps & How Pods Read Them**
> - **ConfigMap (`cm`)** — A namespace-scoped Kubernetes object (`apiVersion: v1`) stored in `etcd` that holds non-sensitive `key: value` pairs or whole config files separately from your container image.
> - **`--from-literal=KEY=VAL`** — A `kubectl create configmap` flag that passes a key and value directly on the command line. You can repeat it multiple times in one command.
> - **`--from-file=<path>`** — A `kubectl create configmap` flag that reads a local file on disk and stores it using the filename as the key and the file contents as the value.
> - **`configMapKeyRef` vs. `envFrom.configMapRef`** — Two ways to inject ConfigMap values as container environment variables: `configMapKeyRef` picks *one specific key* (and lets you rename the env var), while `envFrom.configMapRef` imports *every key* at once.
> - **ConfigMap Volume Mount (File Projection)** — Mounts a ConfigMap as a real directory inside the container where each key becomes a file (e.g., key `message.txt` becomes `/etc/taskpulse/message.txt`).
> - **`subPath`** — An optional `volumeMount` setting that mounts just one single file without hiding other files in the target folder — **caveat:** mounting with `subPath` disables automatic live updates!

### Deep Dive: How ConfigMaps Deliver Data Into a Linux Container

A single **ConfigMap** can store both short values (like `APP_ENV: staging`) and full text/config files (like `message.txt: Hello...` or `nginx.conf: ...`). Once the ConfigMap exists in your namespace, any Pod in that namespace can consume its keys in **two very different ways**:

1. **As Linux Environment Variables (`env` / `envFrom`):**
   - `kubelet` passes the key's value into the container's process environment when the container starts (just like running `APP_ENV=staging python3 server.py` in bash).
   - **Important Linux rule:** In Linux, a process's environment block is **frozen at startup**. If you edit the ConfigMap later while the Pod is already running, the running Python process will **not** see the new `APP_ENV` until you recreate/restart the Pod.
2. **As Mounted Files (`volumes` + `volumeMounts`):**
   - `kubelet` creates a directory on disk containing one file per key (e.g., `/etc/taskpulse/message.txt`) and bind-mounts it into the container.
   - **Bonus feature:** If you edit the ConfigMap later, `kubelet` **automatically re-syncs the mounted files** inside the running container (typically within ~60 seconds) without restarting the Pod — as long as you did *not* use `subPath`!

### Annotated Worked Example: Creating a ConfigMap for `hello-notes`

You can create a ConfigMap either **imperatively** (fastest on CKAD!) or **declaratively** with YAML. Both produce the exact same object in Kubernetes:

**Option A — Fast Imperative CLI (1 command!):**
```bash
kubectl -n demo-ns create configmap notes-config \
  --from-literal=NOTES_ENV=production \
  --from-literal='banner.txt=Welcome to Hello Notes!'
#                ^                                   ^
#                Always wrap values containing spaces or `!` in SINGLE quotes in bash!
#                (In interactive bash, an unquoted `!` triggers history expansion errors!)
```

**Option B — Equivalent Declarative YAML (`notes-config.yaml`):**
```yaml
apiVersion: v1                  # Core API group
kind: ConfigMap                 # Object type
metadata:
  name: notes-config            # Name Pods will reference later
  namespace: demo-ns            # Must be in the SAME namespace as the Pod!
data:                           # Map of key: value pairs (notice NO `spec:` on ConfigMaps!)
  NOTES_ENV: "production"       # Key 1 -> we can inject this as an env var
  banner.txt: "Welcome to Hello Notes!"  # Key 2 -> we can mount this as a file
```
*(Notice a handy YAML detail: ConfigMaps and Secrets use top-level **`data:`** instead of `spec:`!)*

---

### Mission 1: Step-by-Step Guide — Create ConfigMap `taskpulse-config`

Let's create **`taskpulse-config`** in namespace **`ckad-m02`** holding two keys:
- `APP_ENV` = `staging`
- `message.txt` = `Hello from CKAD ConfigMap!`

#### Step 1: Run `kubectl create configmap`

Pay close attention to the **single quotes** around `'message.txt=Hello from CKAD ConfigMap!'` so bash doesn't choke on the spaces or the `!`:

```bash
kubectl -n ckad-m02 create configmap taskpulse-config \
  --from-literal=APP_ENV=staging \
  --from-literal='message.txt=Hello from CKAD ConfigMap!'
```

**What Kubernetes is doing right now:** `kube-apiserver` stores this key-value map in `etcd` under namespace `ckad-m02`. Nothing is running yet — it's just a settings card ready to be plugged into our Pod in Part 4.

#### Watch What's Happening Under the Hood

Inspect the ConfigMap you just created:

```bash
kubectl -n ckad-m02 describe configmap taskpulse-config
```

**What healthy output looks like:**
Under `Data`, you should see:
```text
APP_ENV:
----
staging

message.txt:
----
Hello from CKAD ConfigMap!
```

---

## Part 2: Secrets — Base64 Is Folding Paper, Not Encryption *(~15 min)*

> [!NOTE]
> **Vocabulary Box — Secrets & Base64**
> - **Secret** — A namespace-scoped Kubernetes object (`apiVersion: v1`) dedicated to sensitive data (API tokens, database passwords, TLS private keys) so RBAC can guard it separately from ConfigMaps.
> - **`Opaque` (`generic`)** — The default Secret type for arbitrary key-value pairs. Two other common CKAD types are `kubernetes.io/tls` (for HTTPS `tls.crt` + `tls.key`) and `kubernetes.io/dockerconfigjson` (for private container registry credentials).
> - **Base64 Encoding (vs. Encryption)** — A reversible text encoding (`echo "..." | base64 -d` reverses it instantly) used so binary files (like certificates) or multi-line text can safely live inside JSON/YAML. Base64 is **NOT** encryption!
> - **`secretKeyRef`** — The Pod YAML field that pulls one specific key from a Secret into a container environment variable (the Secret counterpart to `configMapKeyRef`).
> - **`stringData` vs. `data`** — In Secret YAML, `data:` expects values that are *already* base64-encoded, whereas `stringData:` accepts normal plain text and tells the Kubernetes API server to base64-encode them for you automatically.

### Deep Dive: Why Secrets Exist If Base64 Isn't Encryption

Beginners often ask: *"If `base64 -d` reveals a Secret in 1 second, why bother using a Secret instead of a ConfigMap?"*

Great question! Think of base64 as merely **folding a piece of paper in half** so it doesn't accidentally flash across someone's shoulder during a screen share. Real security comes from **four separate protections** Kubernetes gives `Secret` objects that `ConfigMap` objects don't have:
1. **Separate RBAC permissions:** Cluster admins can allow developers to `get configmaps` while strictly blocking `get secrets`.
2. **RAM-only mounts (`tmpfs`):** When a Secret is mounted as a file inside a Pod, `kubelet` stores it in memory (`tmpfs`), never writing plaintext credentials to the worker node's disk.
3. **Scoped delivery:** `kubelet` only fetches a Secret to the exact worker node running a Pod that actually needs it — and deletes it from that node's memory as soon as the Pod stops.
4. **Encryption at rest:** Production clusters turn on `etcd` encryption specifically for `Secret` resources.

### Annotated Worked Example: Creating a Secret for `hello-notes`

**Option A — Fast Imperative CLI (auto-encodes to base64 for you!):**
```bash
kubectl -n demo-ns create secret generic notes-secret \
  --from-literal=db-pass=super-secret-123
#                        └─ `generic` sets `type: Opaque` automatically!
```

**Option B — Equivalent Declarative YAML (`notes-secret.yaml`):**
```yaml
apiVersion: v1
kind: Secret
metadata:
  name: notes-secret
  namespace: demo-ns
type: Opaque                    # Generic key-value secret type
stringData:                     # Plain text! API server converts this into base64 `data:` on apply
  db-pass: "super-secret-123"
```

```yaml
❌ Broken — putting plain text directly under `data:` fails with "illegal base64 data"!
data:
  db-pass: super-secret-123

✅ Fixed — use `stringData:` in YAML, OR use `kubectl create secret generic --from-literal=...`
stringData:
  db-pass: super-secret-123
```

---

### Mission 2: Step-by-Step Guide — Create Secret `taskpulse-secret`

Let's create an **`Opaque`** (`generic`) Secret named **`taskpulse-secret`** in namespace **`ckad-m02`** with key `api-token` = `ckad-super-token-2026`.

#### Step 1: Run `kubectl create secret generic`

```bash
kubectl -n ckad-m02 create secret generic taskpulse-secret \
  --from-literal=api-token=ckad-super-token-2026
```

#### Watch What's Happening Under the Hood

Inspect the stored YAML (notice the base64 string under `data:`), then prove to yourself that base64 is just reversible encoding by decoding it with `base64 -d`:

```bash
kubectl -n ckad-m02 get secret taskpulse-secret -o yaml
kubectl -n ckad-m02 get secret taskpulse-secret -o jsonpath='{.data.api-token}' | base64 -d; echo
```

**What healthy output looks like:**
- The first command shows `type: Opaque` and `api-token: Y2thZC1zdXBlci10b2tlbi0yMDI2`.
- The second command decodes that string right back to **`ckad-super-token-2026`**.

---

## Part 3: Persistent Storage (`StorageClass`, `PV`, `PVC`) *(~25 min)*

> [!NOTE]
> **Vocabulary Box — Ephemeral & Persistent Storage**
> - **Ephemeral vs. Persistent Storage** — *Ephemeral* storage disappears when the Pod is deleted; *persistent* storage lives independently outside the Pod so your files survive crashes, restarts, and Pod deletions.
> - **`emptyDir`** — A temporary (ephemeral) empty directory created on the node when a Pod starts, shared across containers inside that Pod, and deleted forever when the Pod is removed.
> - **PersistentVolume (`PV`)** — A *cluster-scoped* object representing an actual slice of durable disk (capacity, access mode, and **`reclaimPolicy`**: `Delete` wipes the disk when the claim is deleted; `Retain` keeps the data for manual recovery).
> - **PersistentVolumeClaim (`PVC`)** — A *namespace-scoped* storage request ("claim ticket") written by an app developer asking Kubernetes for durable disk of a specific size (e.g., `100Mi`) and access mode.
> - **`StorageClass` (`sc`)** — A *cluster-scoped* storage profile (like `standard` in `kind`, or `gp3` on AWS / `pd-ssd` on GCP) whose **provisioner** automatically creates a matching PV on demand whenever a PVC asks for one (**dynamic provisioning**).
> - **`AccessModes`** — Rules for how worker nodes may mount a volume:
>   - `ReadWriteOnce` (**`RWO`**) — read/write by a single node at a time (most common for block disks and `kind`!).
>   - `ReadOnlyMany` (**`ROX`**) — read-only by many nodes simultaneously.
>   - `ReadWriteMany` (**`RWX`**) — read/write by many nodes simultaneously (e.g., NFS / shared file storage).
>   - `ReadWriteOncePod` (**`RWOP`**) — read/write by strictly one single Pod.
> - **`WaitForFirstConsumer`** — A `StorageClass` binding mode that waits to create and attach the PV until a Pod actually mounts the PVC, ensuring the disk is created on the exact worker node (or cloud availability zone) where the Pod lands.

### Deep Dive: Why Kubernetes Splits Storage Into 3 Objects

Why doesn't a Pod just write `disk: /dev/sdb1` in its YAML? Because developers shouldn't have to care whether the cluster runs on AWS EBS, Google Persistent Disk, Ceph, or a local `kind` host directory!

Instead, Kubernetes separates **who asks for storage** from **how storage is built**:

```text
  Developer writes (in namespace ckad-m02):
    [ PVC: taskpulse-data-pvc ]  "I need 100Mi, ReadWriteOnce"
                 │
                 │  Uses default StorageClass (`standard`)
                 ▼
    [ StorageClass: standard ]   "WaitForFirstConsumer -> dynamic hostpath provisioner"
                 │
                 │  Once a Pod mounts the PVC, provisioner auto-creates:
                 ▼
    [ PV: pvc-xxxx-xxxx ]        Actual durable directory on that exact worker node!
```

Let's inspect our `kind` cluster's StorageClass right now:

```bash
kubectl get storageclass
kubectl describe storageclass standard
```

Look at two lines in the output:
- `standard (default)` — because it is marked `(default)`, any PVC that omits `storageClassName` automatically uses `standard`.
- `VolumeBindingMode: WaitForFirstConsumer` — remember this!

### Annotated Worked Example: Complete PVC YAML for `hello-notes`

Here is a complete, minimal PersistentVolumeClaim requesting `200Mi` of `ReadWriteOnce` storage using the cluster's default StorageClass:

```yaml
apiVersion: v1                  # Core API group
kind: PersistentVolumeClaim     # Object type (short CLI name: `pvc`)
metadata:
  name: hello-notes-pvc         # Name your Pod will reference in `claimName:`
  namespace: demo-ns            # Must be in the SAME namespace as the Pod!
spec:
  accessModes:                  # List of access modes (note the `- `)
    - ReadWriteOnce             # Read/write on a single worker node
  resources:
    requests:
      storage: 200Mi            # Minimum disk size requested (`Mi` = Mebibytes, `Gi` = Gibibytes)
```
*(Because we omit `storageClassName:`, Kubernetes automatically selects the cluster's default `standard` StorageClass.)*

---

### Mission 3: Step-by-Step Guide — Create PersistentVolumeClaim `taskpulse-data-pvc`

> **Before You Run It — Predict!**
> You are about to create `taskpulse-data-pvc` *before* creating any Pod that mounts it. Right after `kubectl apply -f pvc.yaml`, will `kubectl -n ckad-m02 get pvc` show **`Bound`** or **`Pending`**? Think back to `VolumeBindingMode: WaitForFirstConsumer`!

#### Step 1: Copy the starter PVC template and open it

```bash
cd ~/ckad-lab/modules/02-config-secrets-storage
cp starter/pvc.yaml.starter pvc.yaml
nano pvc.yaml
```

#### Step 2: Fill in the two `# TODO` lines in `pvc.yaml`

Using the `hello-notes-pvc` example above as your model:
1. Under `accessModes:`, add `- ReadWriteOnce` (indented 4 spaces under `spec:` — aligned with the `# TODO` comment).
2. Under `requests:`, add `storage: 100Mi` (indented 6 spaces).

<details>
<summary>Double-check your complete pvc.yaml</summary>

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: taskpulse-data-pvc
  namespace: ckad-m02
spec:
  accessModes:
    - ReadWriteOnce
  resources:
    requests:
      storage: 100Mi
```

</details>

Save and close `pvc.yaml`.

#### Step 3: Apply `pvc.yaml` and inspect its status

```bash
kubectl apply -f pvc.yaml
kubectl -n ckad-m02 get pvc
kubectl -n ckad-m02 describe pvc taskpulse-data-pvc
```

**What healthy output looks like:**
Was your prediction right?! `kubectl get pvc` shows **`STATUS: Pending`**, and `describe pvc` shows the event:
`waiting for first consumer to be created before binding`.

That is 100% normal and expected! Because `standard` uses `WaitForFirstConsumer`, Kubernetes is smartly waiting until we create our `taskpulse-api` Pod in Part 4 so it knows *which* worker node (`ckad-lab-worker` vs. `ckad-lab-worker2`) to provision the disk on.

---

## Part 4: Wiring Everything Into `taskpulse-api` (and the `fsGroup` Trap!) *(~35 min)*

> [!NOTE]
> **Vocabulary Box — Mounting Volumes & Non-Root Linux Permissions**
> - **`spec.volumes` vs. `spec.containers[].volumeMounts`** — A two-step link in Pod YAML:
>   1. **`spec.volumes`** (Pod level) declares *what* storage source to attach to the Pod (a PVC, ConfigMap, Secret, or `emptyDir`) and gives it a local nickname (`name: data-vol`).
>   2. **`spec.containers[].volumeMounts`** (Container level) plugs that **exact same nickname** (`name: data-vol`) into a directory path (`mountPath: /data`) inside the container's filesystem.
> - **`configMap.items`** — An optional filter inside a ConfigMap volume definition that chooses *only specific keys* (e.g., `message.txt`) to appear as files in the mounted directory, keeping unrelated keys (like `APP_ENV`) out of `/etc/taskpulse/`.
> - **`securityContext.fsGroup`** — A **Pod-level** setting telling `kubelet` to run `chgrp <GID>` and `chmod g+ws` (group-write + `setgid`) on mounted volumes *before* starting your containers, so non-root users (like UID `1000`) can write files to freshly provisioned disks.
> - **`Pending` vs. `Bound` (PVC Status)** — `Pending` means no PV is attached yet; `Bound` means a PV is provisioned and actively linked to the PVC.

### Deep Dive: The Two-Step Volume Link & The Famous `fsGroup` Permission Trap

#### 1. How `volumes` and `volumeMounts` connect (Match the Nicknames!)

Think of `spec.volumes` as plugging cables into the back of the Pod, and `volumeMounts` as connecting the other end of each cable to a folder inside your container. The **only thing that connects them** is matching `name:` strings!

```text
  Container (`api`) volumeMounts:                 Pod spec.volumes:
  ┌──────────────────────────────┐                ┌────────────────────────────────────────┐
  │ name: config-msg ────────────┼──must match───▶│ name: config-msg                       │
  │ mountPath: /etc/taskpulse    │                │ configMap: { name: taskpulse-config }  │
  │ readOnly: true               │                └────────────────────────────────────────┘
  │                              │
  │ name: data-vol ──────────────┼──must match───▶┌────────────────────────────────────────┐
  │ mountPath: /data             │                │ name: data-vol                         │
  └──────────────────────────────┘                │ persistentVolumeClaim:                 │
                                                  │   claimName: taskpulse-data-pvc        │
                                                  └────────────────────────────────────────┘
```

#### 2. The Classic Non-Root + PVC Permission Trap (`fsGroup`)

Remember in Module 00 we carefully made `taskpulse-api:1.0` run as non-root **UID `1000`** (`USER 1000`) and chowned `/data` to `1000:1000` inside the image?

Here is the real-world Linux surprise: **mounting a brand-new host volume at `/data` completely hides whatever `/data` folder was baked into the image!** And the brand-new directory created by `kind`'s storage provisioner is owned by **`root:root` (`0755`)**!

Without `fsGroup`, `server.py` (running as UID `1000`) tries to write `/data/tasks.json` and immediately crashes with **`PermissionError: [Errno 13] Permission denied: '/data/tasks.json'`** (HTTP 500).

```yaml
❌ Broken — mounted /data is root:root (0755), so UID 1000 gets Permission Denied!
# (Also broken: putting fsGroup inside spec.containers[0].securityContext — Kubernetes rejects it!)

✅ Fixed — Pod-level spec.securityContext tells kubelet to chgrp 1000 + g+ws on /data before start!
spec:
  securityContext:
    fsGroup: 1000
```

> **Why does `fsGroup` belong at the Pod level (`spec.securityContext`) instead of inside a container?**
> Because volumes belong to the whole **Pod** (the shared kitchen!) and can be mounted by multiple containers. Setting `fsGroup: 1000` at the Pod level tells `kubelet` to apply group ownership (`GID 1000`, `drwxrwsr-x`) to the Pod's mounted volumes before launching any container.

---

### Annotated Worked Example: Complete Wired Pod YAML for `hello-notes`

Read every single block of this complete, real Pod YAML for our fictional **`hello-notes`** app before editing `taskpulse-api`. Notice the exact indentation of every single field!

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: hello-notes
  namespace: demo-ns
  labels:
    app: hello-notes
spec:
  # 1. Pod-level securityContext: kubelet sets group=1000 & g+ws on mounted volumes!
  securityContext:
    fsGroup: 1000

  containers:
    - name: web
      image: hello-notes:0.1
      imagePullPolicy: IfNotPresent
      ports:
        - containerPort: 9000

      # 2. Environment variables pulled from a ConfigMap and a Secret
      env:
        - name: NOTES_ENV               # Name of the env var inside Python (os.environ["NOTES_ENV"])
          valueFrom:
            configMapKeyRef:            # Pull 1 specific key from a ConfigMap
              name: notes-config        # ConfigMap object name
              key: NOTES_ENV            # Key inside that ConfigMap
        - name: DB_PASSWORD             # Name of the env var inside Python
          valueFrom:
            secretKeyRef:               # Pull 1 specific key from a Secret
              name: notes-secret        # Secret object name
              key: db-pass              # Key inside that Secret (Kubernetes auto-decodes base64!)

      # 3. Plug our two Pod volumes into folders inside this container
      volumeMounts:
        - name: banner-vol              # Matches `spec.volumes[0].name` below!
          mountPath: /etc/notes         # Folder path inside container -> /etc/notes/banner.txt
          readOnly: true                # Good practice: config files shouldn't be modified by app
        - name: storage-vol             # Matches `spec.volumes[1].name` below!
          mountPath: /var/notes         # Folder path inside container where app writes data

  # 4. Declare the Pod's volumes (sibling of `containers:`, indented 2 spaces under `spec:`)
  volumes:
    - name: banner-vol                  # Local nickname matched by volumeMounts above
      configMap:
        name: notes-config              # Existing ConfigMap name
        items:                          # Optional filter: project ONLY banner.txt (not NOTES_ENV!)
          - key: banner.txt             # Key name inside the ConfigMap
            path: banner.txt            # Filename created inside mountPath (/etc/notes/banner.txt)
    - name: storage-vol                 # Local nickname matched by volumeMounts above
      persistentVolumeClaim:
        claimName: hello-notes-pvc      # Existing PVC name
```

Take 15 seconds to trace the indentation of **`volumes:`** at the bottom: it aligns directly with **`containers:`** and **`securityContext:`** (2 spaces under `spec:`), NOT inside `containers:`! That is the #1 indentation mistake people make on their first volume Pod.

---

### Mission 4: Step-by-Step Guide — Deploy `taskpulse-api` Wired to ConfigMap, Secret & PVC

Now let's wire **`taskpulse-config`**, **`taskpulse-secret`**, and **`taskpulse-data-pvc`** into Pod **`taskpulse-api`** in namespace **`ckad-m02`**!

#### Step 1: Copy the starter Pod template and open it

```bash
cd ~/ckad-lab/modules/02-config-secrets-storage
cp starter/pod.yaml.starter pod.yaml
nano pod.yaml
```

You'll see 7 clear `# TODO` comments inside `pod.yaml`. Let's fill them in block by block!

#### Step 2: Fill in `pod.yaml` block by block

1. **Under `# TODO 1` (Pod-level `securityContext`, indented 2 spaces under `spec:`):**
   ```yaml
     securityContext:
       fsGroup: 1000
   ```
2. **Under `# TODO 2` & `# TODO 3` (Inside `containers[0].env:`, indented 8 spaces):**
   Wire `APP_ENV` from ConfigMap `taskpulse-config` (key `APP_ENV`) and `API_TOKEN` from Secret `taskpulse-secret` (key `api-token`):
   ```yaml
         env:
           - name: APP_ENV
             valueFrom:
               configMapKeyRef:
                 name: taskpulse-config
                 key: APP_ENV
           - name: API_TOKEN
             valueFrom:
               secretKeyRef:
                 name: taskpulse-secret
                 key: api-token
   ```
3. **Under `# TODO 4` & `# TODO 5` (Inside `containers[0].volumeMounts:`, indented 8 spaces):**
   Mount the ConfigMap volume (`config-msg`) at `/etc/taskpulse` (`readOnly: true`) and the PVC volume (`data-vol`) at `/data`:
   ```yaml
         volumeMounts:
           - name: config-msg
             mountPath: /etc/taskpulse
             readOnly: true
           - name: data-vol
             mountPath: /data
   ```
4. **Under `# TODO 6` & `# TODO 7` (Under Pod-level `spec.volumes:`, indented 4 spaces):**
   Define `config-msg` (projecting key `message.txt` from `taskpulse-config`) and `data-vol` (referencing `taskpulse-data-pvc`):
   ```yaml
     volumes:
       - name: config-msg
         configMap:
           name: taskpulse-config
           items:
             - key: message.txt
               path: message.txt
       - name: data-vol
         persistentVolumeClaim:
           claimName: taskpulse-data-pvc
   ```

<details>
<summary>Double-check your complete pod.yaml before applying</summary>

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: taskpulse-api
  namespace: ckad-m02
  labels:
    app: taskpulse
    tier: api
spec:
  securityContext:
    fsGroup: 1000
  containers:
    - name: api
      image: taskpulse-api:1.0
      imagePullPolicy: IfNotPresent
      ports:
        - containerPort: 8080
      env:
        - name: APP_ENV
          valueFrom:
            configMapKeyRef:
              name: taskpulse-config
              key: APP_ENV
        - name: API_TOKEN
          valueFrom:
            secretKeyRef:
              name: taskpulse-secret
              key: api-token
      volumeMounts:
        - name: config-msg
          mountPath: /etc/taskpulse
          readOnly: true
        - name: data-vol
          mountPath: /data
  volumes:
    - name: config-msg
      configMap:
        name: taskpulse-config
        items:
          - key: message.txt
            path: message.txt
    - name: data-vol
      persistentVolumeClaim:
        claimName: taskpulse-data-pvc
```

</details>

Save and close `pod.yaml`.

#### Step 3: Apply `pod.yaml` and wait for `Running` (`1/1`)

```bash
kubectl apply -f pod.yaml
kubectl -n ckad-m02 get pod taskpulse-api -w
```
*(Press `Ctrl+C` once `STATUS` becomes `Running` and `READY` shows `1/1` — usually within 3–5 seconds!)*

**What Kubernetes just did behind the scenes:**
1. `kube-scheduler` picked a worker node for `taskpulse-api`.
2. Seeing a consumer for `taskpulse-data-pvc`, the `standard` StorageClass provisioner dynamically created a real **PersistentVolume (PV)** on that exact node and flipped your PVC from `Pending` → **`Bound`**.
3. `kubelet` mounted the PV at `/data`, applied `fsGroup: 1000` (`chgrp 1000` + `chmod g+ws`), projected `message.txt` into `/etc/taskpulse/message.txt`, injected `APP_ENV` and decoded `API_TOKEN` as env vars, and started `taskpulse-api:1.0`!

#### Watch What's Happening Under the Hood

Inspect the Bound PVC, check Linux permissions on `/data`, verify the mounted ConfigMap file, and hit both live HTTP endpoints:

```bash
# 1. Watch the PVC now show Bound (and see the dynamically provisioned PV!)
kubectl -n ckad-m02 get pvc,pv

# 2. Check Linux permissions on /data and read the mounted ConfigMap file
kubectl -n ckad-m02 exec taskpulse-api -- ls -ld /data
kubectl -n ckad-m02 exec taskpulse-api -- cat /etc/taskpulse/message.txt; echo

# 3. Hit GET / and GET /secret-check inside the container
kubectl -n ckad-m02 exec taskpulse-api -- \
  python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/').read().decode())"

kubectl -n ckad-m02 exec taskpulse-api -- \
  python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/secret-check').read().decode())"
```

**What healthy output looks like:**
- `get pvc` shows `taskpulse-data-pvc` with `STATUS: Bound` and `ACCESS MODES: RWO`.
- `ls -ld /data` shows **`drwxrwsr-x ... root appuser ... /data`** — notice the group is `appuser` (`1000`) and the `w` + `s` (`setgid`) permissions came straight from `fsGroup: 1000`!
- `cat /etc/taskpulse/message.txt` prints `Hello from CKAD ConfigMap!`.
- `GET /` prints JSON containing `"environment": "staging"` AND `"message": "Hello from CKAD ConfigMap!"`.
- `GET /secret-check` prints `{"configured": true, "source": "env", "length": 21}` — proving the decoded `API_TOKEN` arrived safely without leaking its value!

---

## Part 5: Prove Your Data Actually Persists *(~10 min)*

Now let's test writing real data through the HTTP API (`POST /tasks`) onto `/data/tasks.json` inside our PVC.

> **Before You Run It — Predict!**
> After you `POST` a task to `/tasks` below, imagine you completely **delete** the `taskpulse-api` Pod (`kubectl -n ckad-m02 delete pod taskpulse-api`) and then recreate it with `kubectl apply -f pod.yaml` (still mounting `taskpulse-data-pvc`). Will `"Persist via PVC"` still be sitting in `/data/tasks.json` when the brand-new Pod boots up?

### Mission 5: Step-by-Step Guide — Persist a Task & Inspect `/data/tasks.json`

#### Step 1: Send a `POST /tasks` request to write to `/data/tasks.json`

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
```

#### Step 2: Read it back via HTTP `GET /tasks` and directly from `/data/tasks.json`

```bash
kubectl -n ckad-m02 exec taskpulse-api -- \
  python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/tasks').read().decode())"

kubectl -n ckad-m02 exec taskpulse-api -- cat /data/tasks.json; echo
```

**What healthy output looks like:**
- `POST /tasks` succeeds with no permission errors and returns the created JSON task object.
- `GET /tasks` and `cat /data/tasks.json` both show `"title": "Persist via PVC"` stored cleanly on the persistent volume!

#### Optional Bonus Experiment (Witness Persistence First-Hand!)

Want to prove that data truly outlives the Pod? Delete `taskpulse-api`, recreate it from `pod.yaml`, and query `/tasks` again:

```bash
kubectl -n ckad-m02 delete pod taskpulse-api
kubectl apply -f pod.yaml
kubectl -n ckad-m02 wait --for=condition=Ready pod/taskpulse-api --timeout=30s
kubectl -n ckad-m02 exec taskpulse-api -- cat /data/tasks.json; echo
```
`"Persist via PVC"` is still right there — a brand-new container, the exact same persistent disk!

---

## CKAD Bonus Patterns: Downward API, Projected Volumes & the Volume-Mount Overwrite Trap

Before you run `./verify.sh`, lock in three compact volume & config patterns that show up regularly on the CKAD exam (no extra lab steps required — just read and keep these YAML shapes handy!):

> [!NOTE]
> **Vocabulary Box — Advanced Config & Volume Patterns**
> - **Downward API (`fieldRef`)** — Lets a Pod expose its own live Kubernetes metadata (such as `metadata.name`, `metadata.namespace`, or `status.podIP`) to containers as environment variables or mounted files without calling the Kubernetes API.
> - **Projected Volume (`projected`)** — A single Pod volume that combines multiple read-only sources (ConfigMaps, Secrets, Downward API fields, ServiceAccount tokens) into **one** clean directory inside the container.
> - **`subPath`** — A `volumeMounts[]` option that mounts one single file or subfolder from a volume into a container path *without* hiding pre-existing files in the target directory (trade-off: disables live ConfigMap/Secret file updates).

### 1. Injecting Pod Metadata with the Downward API (`valueFrom.fieldRef`)

Need your container to know its own Pod name, Namespace, or IP address for structured logs or tracing? Pull them straight from the Pod object via `valueFrom.fieldRef`:

```yaml
env:
  - name: POD_NAME
    valueFrom:
      fieldRef:
        fieldPath: metadata.name       # Injects the Pod's own name
  - name: POD_NAMESPACE
    valueFrom:
      fieldRef:
        fieldPath: metadata.namespace  # Injects the Pod's namespace (e.g. ckad-m02)
  - name: POD_IP
    valueFrom:
      fieldRef:
        fieldPath: status.podIP        # Injects the Pod's assigned cluster IP
```

### 2. Merging ConfigMap + Secret Into One Folder (`projected` Volume)

Instead of juggling multiple `volumeMounts`, a **`projected`** volume layers several read-only sources into one target directory (e.g., `/etc/app-config` containing both `message.txt` and `api-token`):

```yaml
spec:
  containers:
    - name: api
      image: taskpulse-api:1.0
      volumeMounts:
        - name: all-config
          mountPath: /etc/app-config   # Holds files from BOTH sources below!
          readOnly: true
  volumes:
    - name: all-config
      projected:
        sources:
          - configMap:
              name: taskpulse-config
              items:
                - key: message.txt
                  path: message.txt    # -> /etc/app-config/message.txt
          - secret:
              name: taskpulse-secret
              items:
                - key: api-token
                  path: token          # -> /etc/app-config/token
```

### 3. Exam Trap: Mounting a Volume Over an Existing Directory Wipes Out Image Files!

In Linux, mounting an empty volume (like `emptyDir` or a fresh PVC) onto an existing folder **completely shadows everything baked into the container image under that path**. For example, many images like `nginx` expect `/var/log/nginx/` to already exist inside `/var/log`:

```yaml
❌ Broken — mounting emptyDir onto /var/log hides /var/log/nginx (and every other image file in /var/log)!
volumeMounts:
  - name: shared-logs
    mountPath: /var/log

✅ Fixed — mount to a dedicated subfolder so existing image directories stay intact
volumeMounts:
  - name: shared-logs
    mountPath: /var/log/nginx          # Or a fresh path like /var/log/taskpulse

✅ Fixed (single-file ConfigMap mount) — use subPath so existing files in /etc/nginx remain visible
volumeMounts:
  - name: nginx-cfg
    mountPath: /etc/nginx/conf.d/custom.conf
    subPath: custom.conf               # Mounts ONLY this file; doesn't hide sibling files!
```

---

## Verify & Lock It In *(~10 min)*

Run the automated verifier (it checks your ConfigMap, Secret, Bound PVC, live `/` and `/secret-check` responses, and performs a live `POST /tasks` + `GET /tasks` write test):

```bash
cd ~/ckad-lab/modules/02-config-secrets-storage
./verify.sh
```

Once every check is green, compare your manifests with [solution/solution.md](solution/solution.md).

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
   Add <code>fsGroup: 1000</code> under Pod-level <code>spec.securityContext</code>. Before starting the container, kubelet changes the mounted volume's group ownership to GID <code>1000</code> and sets group-write + setgid (<code>g+ws</code>) permissions so UID 1000 can write to it.
   </details>

**Up next →** Right now every Pod only runs one container at a time. In **Module 03**, we team up multiple containers inside the same apartment (**Init Containers** & **Native Sidecars**) and introduce **DaemonSets**, **Jobs**, and **CronJobs**.
