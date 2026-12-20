# Module 03 — Multi-Container Pods, DaemonSets, Jobs & CronJobs

> ⏱ **Estimated Duration:** ~2h 15m *(reading + hands-on lab + verification)*

*CKAD Focus: Domain 1 (Application Design & Build, 20%) — Init Containers, Sidecar (classic & native), Adapter, Ambassador, DaemonSets, Jobs, and CronJobs.*
*Need a quick term lookup anytime? Keep the [Plain-English Glossary](../../docs/glossary.md) open in another tab.*

> [!TIP]
> **How to approach this module:** Up until now, every Pod you deployed ran a single container by itself. Today you unlock two huge Kubernetes superpowers: **teaming up helper containers inside one Pod** (Part 1), and handing Pod management over to **Workload Controllers** that automatically run Pods on every node (Part 2), run finite batch work to completion (Part 3), and run scheduled jobs on a timer (Part 4). Every part starts with full theory and a complete line-by-line worked example before walking you step by step through the exercise.

---

## The Problem Today *(~5 min)*

In Module 02, `taskpulse-api` got external configuration, a Secret, and persistent storage. Now the operations team hands you four real-world production requests:

1. **Prep + Log Streaming without touching app code:** Whenever `taskpulse-api` starts fresh, **seed 2 starter tasks** into `/data` *before* the HTTP server opens its doors — and **stream `/var/log/taskpulse/api.log` to stdout** without modifying a single line of Python.
2. **Cluster-wide node agent:** Run a tiny **monitoring agent on every worker node** automatically — including any brand-new worker node added to the cluster next month.
3. **Parallel batch crunching:** Process **4 batch items** using `taskpulse-worker:1.0`, running **2 workers at a time**, automatically retrying if one fails, and stopping cleanly once all 4 succeed.
4. **Recurring scheduled reports:** Run a **summary report every 5 minutes** without ever letting two overlapping reports run at the same time.

> [!NOTE]
> **Vocabulary Box — What Is a Workload Controller?**
> - **Workload Controller** — A background Kubernetes manager object (such as a `DaemonSet`, `Job`, `CronJob`, or `Deployment`) that continuously watches the cluster and automatically creates, replaces, or schedules Pods to match your desired rules.
> - **Pod Template (`spec.template`)** — A nested Pod blueprint inside a controller's YAML. You don't create Pods by hand anymore — you hand the controller a `template`, and the controller stamps out Pods for you!

None of these four jobs belong inside a fragile bash script or a manually launched bare Pod. Kubernetes has a purpose-built pattern or workload controller for each one.

### Initialize Your Module 03 Workspace

Run `./setup.sh` to create a fresh **`ckad-m03`** namespace and confirm all images (including `busybox:1.36`) are ready:

```bash
cd ~/ckad-lab/modules/03-multi-container-and-batch
./setup.sh
```

---

## Part 1: Multi-Container Pods (Init Containers & Sidecars) *(~45 min)*

> [!NOTE]
> **Vocabulary Box — Multi-Container Patterns & Shared Volumes**
> - **Multi-Container Pod** — A single Pod running two or more tightly coupled containers side by side so they share `localhost` and shared storage volumes without bloating your main app's codebase or Docker image.
> - **Init Container (`spec.initContainers`)** — A one-shot setup container that runs *before* any main app container starts and **must exit `0`** before Kubernetes moves on to the next container. If you list multiple init containers, they run **one by one in strict order**.
> - **Sidecar Container (Classic vs. Native `restartPolicy: Always`)** — A helper container running alongside your main app (for example, tailing a log file or syncing configs).
>   - **Classic Sidecar:** Placed under `spec.containers` alongside your main app. Starts in parallel (no startup ordering guarantee) — and in a batch `Job`, a forever-running classic sidecar prevents the Job from ever finishing!
>   - **Kubernetes Native Sidecar *(CKAD favorite!)*:** Placed under `spec.initContainers` with **`restartPolicy: Always`**. Starts *in order* before your main app, stays running alongside it, and **automatically shuts down** once the main containers finish!
> - **Adapter Pattern** — A sidecar that acts as a translator, converting an app's custom logs or metrics into a standard format expected by monitoring systems like Prometheus.
> - **Ambassador Pattern** — A sidecar that acts as a local network proxy on `127.0.0.1`, handling external service discovery, TLS encryption, or database connection pooling on behalf of the main app.
> - **Shared `emptyDir` Volume (`emptyDir: {}`)** — A temporary, Pod-scoped directory created empty when the Pod starts and mounted into multiple containers at once, so one container can write files (`tasks.json` or `api.log`) and another can read them immediately.
> - **`runAsUser` / `runAsGroup`** — `securityContext` fields forcing containers to run as a specific numeric Linux UID and GID, preventing `root` vs. non-root file ownership clashes when combining images from different authors.

### Deep Dive: How Multiple Containers Team Up Inside One Pod

Remember our Module 01 mental model of a Pod as a **shared apartment**? Containers inside the same Pod share the exact same IP/`localhost` and can mount the exact same **shared volumes** (like `emptyDir: {}`), while keeping their own separate images and processes.

Think of the four CKAD multi-container patterns like roles in a restaurant kitchen:

1. **Init Container = The Prep Cook.** Shows up *before* the restaurant opens, preps the ingredients (seeds `/data/tasks.json`, waits for a database to come online, or downloads config), exits cleanly (`exit 0`), and goes home. The main containers **never start** until every prep cook finishes!
2. **Sidecar = The Desk Assistant.** Sits next to your main app the entire time it's open, doing supporting chores (like reading `api.log` from a shared `emptyDir` and streaming it to `stdout` for log collection).
   - Notice why **Kubernetes Native Sidecars** (`initContainers` + `restartPolicy: Always`) are so clever: because `log-shipper` sits in `initContainers` right *after* `seed-data`, Kubernetes guarantees this exact startup sequence:
     **Step 1:** `seed-data` runs → writes `/data/tasks.json` → exits `0`.
     **Step 2:** `log-shipper` starts (`restartPolicy: Always`) → creates `/var/log/taskpulse/api.log` and begins `tail -f` → stays alive!
     **Step 3:** `api` starts → immediately reads the 2 seeded tasks from `/data` AND writes logs to `/var/log/taskpulse/api.log` while `log-shipper` streams every line from second zero!
3. **Adapter = The Translator Sidecar.** Reads legacy/custom output from the main app and reformats it into standard JSON or Prometheus metrics.
4. **Ambassador = The Local Proxy Sidecar.** Your app connects to `127.0.0.1:5432` and the ambassador proxies that connection cleanly to whichever remote database replica is currently primary.

```text
  +--------------------------------------------------------------------+
  | Pod: taskpulse-stack   (UID 1000 / GID 1000 / fsGroup 1000)        |
  |                                                                    |
  |  Step 1 (Init Container — runs FIRST & exits 0):                   |
  |    [ seed-data ] ──writes tasks.json──▶ ( emptyDir: data-vol )     |
  |                                                 │                  |
  |  Step 2 (Native Sidecar — starts BEFORE api):   │                  |
  |    [ log-shipper ] ◀──tails api.log── ( emptyDir: log-vol )        |
  |                                                 ▲                  |
  |  Step 3 (Main App — runs alongside sidecar):    │ writes api.log   |
  |    [    api    ] ──reads/writes tasks.json──────┘                  |
  +--------------------------------------------------------------------+
```

### Watch Out for the Cross-Image Linux Permission Trap!

Here is a subtle Linux bug that bites people constantly in multi-container Pods:
- Our `taskpulse-api:1.0` image has `USER 1000` (non-root).
- The official `busybox:1.36` image has **no `USER` directive**, so it defaults to **`root` (UID `0`)**!

If `log-shipper` (`busybox:1.36`) runs `touch /var/log/taskpulse/api.log` as `root`, Linux creates `api.log` owned by **`root:root` (`-rw-r--r--`)** — and then `api` (UID `1000`) immediately gets **`Permission denied`** when it tries to append log lines!

```yaml
❌ Broken — busybox runs as root (UID 0), creates root-owned api.log -> api (UID 1000) can't write!
# (no Pod securityContext)

✅ Fixed — Pod-level securityContext forces ALL containers in the Pod to run as UID 1000 / GID 1000!
spec:
  securityContext:
    runAsUser: 1000
    runAsGroup: 1000
    fsGroup: 1000
```

---

### Annotated Worked Example: Multi-Container Pod YAML for `demo-notes-stack`

Study this complete, real multi-container Pod (Init Container + Native Sidecar + Main App + 2 shared `emptyDir` volumes) line by line:

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: demo-notes-stack
  namespace: demo-ns
spec:
  # 1. Force EVERY container in this Pod to share UID/GID 1000 so shared files are writable by all!
  securityContext:
    runAsUser: 1000
    runAsGroup: 1000
    fsGroup: 1000

  # 2. initContainers run strictly in order BEFORE spec.containers starts.
  initContainers:
    # Init 1 (regular prep cook — NO restartPolicy): runs once and exits 0.
    - name: init-seed
      image: demo-cli:1.0
      imagePullPolicy: IfNotPresent
      args:
        - "--action=seed"
      volumeMounts:
        - name: notes-data
          mountPath: /var/notes

    # Init 2 (Kubernetes NATIVE Sidecar — HAS `restartPolicy: Always`!):
    # Starts AFTER init-seed finishes, stays running alongside `web`, and stops if `web` finishes.
    - name: log-tailer
      image: busybox:1.36
      imagePullPolicy: IfNotPresent
      restartPolicy: Always             # <-- This single line makes it a Native Sidecar!
      command:                          # Shell needed because we use `&&`!
        - sh
        - -c
        - "touch /var/log/notes/app.log && tail -f /var/log/notes/app.log"
      volumeMounts:
        - name: notes-logs
          mountPath: /var/log/notes

  # 3. Main application container(s)
  containers:
    - name: web
      image: hello-notes:0.1
      imagePullPolicy: IfNotPresent
      ports:
        - containerPort: 9000
      env:                              # Plain literal env vars use `name:` + `value:`
        - name: LOG_FILE
          value: /var/log/notes/app.log
      volumeMounts:                     # Mounts BOTH shared volumes!
        - name: notes-data
          mountPath: /var/notes
        - name: notes-logs
          mountPath: /var/log/notes

  # 4. Two emptyDir volumes shared across the containers above (`{}` means default node disk)
  volumes:
    - name: notes-data
      emptyDir: {}
    - name: notes-logs
      emptyDir: {}
```

*(Note on **Classic Sidecar**: If you ever want a classic sidecar instead of a native sidecar, simply remove `restartPolicy: Always` from `log-tailer` and move its block into `spec.containers:` right below `web`. In Mission 1 below, `verify.sh` accepts **both** styles — we'll build the modern **Native Sidecar** style so you learn the current CKAD exam pattern!)*

---

### Mission 1: Step-by-Step Guide — Build Multi-Container Pod `taskpulse-stack`

Let's assemble **`taskpulse-stack`** in namespace **`ckad-m03`** using `starter/pod-stack.yaml.starter`!

#### Step 1: Copy the starter template and open it

```bash
cd ~/ckad-lab/modules/03-multi-container-and-batch
cp starter/pod-stack.yaml.starter pod-stack.yaml
nano pod-stack.yaml
```

#### Step 2: Fill in `pod-stack.yaml` block by block

Follow the `# TODO` markers from top to bottom (matching the indentation of `demo-notes-stack` above):

1. **Under `# TODO 1` (Pod-level `securityContext`, 2 spaces under `spec:`):**
   ```yaml
     securityContext:
       runAsUser: 1000
       runAsGroup: 1000
       fsGroup: 1000
   ```
2. **Under `# TODO 2` & `# TODO 3` (Inside `initContainers` → `seed-data`):**
   ```yaml
         args:
           - "--mode=seed"
           - "--data-dir=/data"
         volumeMounts:
           - name: data-vol
             mountPath: /data
   ```
3. **Add Native Sidecar `log-shipper` right after `seed-data` inside `initContainers:`** (indented 4 spaces — aligned with `- name: seed-data`!):
   ```yaml
       - name: log-shipper
         image: busybox:1.36
         imagePullPolicy: IfNotPresent
         restartPolicy: Always
         command:
           - sh
           - -c
           - "touch /var/log/taskpulse/api.log && tail -f /var/log/taskpulse/api.log"
         volumeMounts:
           - name: log-vol
             mountPath: /var/log/taskpulse
   ```
   *(Double-check: `restartPolicy: Always` goes ONLY on `log-shipper`, NEVER on `seed-data`!)*
4. **Under `# TODO 4` & `# TODO 5` (Inside `containers` → `api`):**
   ```yaml
         env:
           - name: LOG_FILE
             value: /var/log/taskpulse/api.log
           - name: DATA_DIR
             value: /data
         volumeMounts:
           - name: data-vol
             mountPath: /data
           - name: log-vol
             mountPath: /var/log/taskpulse
   ```
   *(Skip `# TODO 6` since we placed `log-shipper` as a native sidecar in `initContainers`!)*
5. **Under `# TODO 7` (Pod-level `volumes:`, aligned with `containers:`):**
   ```yaml
     volumes:
       - name: data-vol
         emptyDir: {}
       - name: log-vol
         emptyDir: {}
   ```

<details>
<summary>Double-check your complete pod-stack.yaml before applying</summary>

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: taskpulse-stack
  namespace: ckad-m03
  labels:
    app: taskpulse-stack
spec:
  securityContext:
    runAsUser: 1000
    runAsGroup: 1000
    fsGroup: 1000
  initContainers:
    - name: seed-data
      image: taskpulse-worker:1.0
      imagePullPolicy: IfNotPresent
      args:
        - "--mode=seed"
        - "--data-dir=/data"
      volumeMounts:
        - name: data-vol
          mountPath: /data
    - name: log-shipper
      image: busybox:1.36
      imagePullPolicy: IfNotPresent
      restartPolicy: Always
      command:
        - sh
        - -c
        - "touch /var/log/taskpulse/api.log && tail -f /var/log/taskpulse/api.log"
      volumeMounts:
        - name: log-vol
          mountPath: /var/log/taskpulse
  containers:
    - name: api
      image: taskpulse-api:1.0
      imagePullPolicy: IfNotPresent
      ports:
        - containerPort: 8080
      env:
        - name: LOG_FILE
          value: /var/log/taskpulse/api.log
        - name: DATA_DIR
          value: /data
      volumeMounts:
        - name: data-vol
          mountPath: /data
        - name: log-vol
          mountPath: /var/log/taskpulse
  volumes:
    - name: data-vol
      emptyDir: {}
    - name: log-vol
      emptyDir: {}
```

</details>

Save and close `pod-stack.yaml`.

#### Step 3: Apply `pod-stack.yaml` and watch all 3 containers coordinate!

```bash
kubectl apply -f pod-stack.yaml
kubectl -n ckad-m03 get pod taskpulse-stack -w
```
*(Press `Ctrl+C` once `STATUS` reaches `Running` and `READY` shows `2/2` — counting both `api` and native sidecar `log-shipper`!)*

#### Watch What's Happening Under the Hood

Inspect each container's logs separately using `-c <container-name>`, then query `GET /tasks` to prove `seed-data` populated 2 tasks AND `log-shipper` streamed the HTTP request log line!

```bash
# 1. Check the exact startup sequence in Events at the bottom
kubectl -n ckad-m03 describe pod taskpulse-stack

# 2. Check the init container's logs (even though it already exited!)
kubectl -n ckad-m03 logs taskpulse-stack -c seed-data

# 3. Hit GET /tasks inside `api` (proves 2 seeded tasks AND writes a log line to api.log)
kubectl -n ckad-m03 exec taskpulse-stack -c api -- \
  python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/tasks').read().decode())"

# 4. Read the sidecar's stdout — it should be streaming api's log lines!
kubectl -n ckad-m03 logs taskpulse-stack -c log-shipper
```

**What healthy output looks like:**
- `seed-data` logs print `Seeded 2 initial tasks into /data/tasks.json.`
- `GET /tasks` returns JSON with **`"count": 2`** (the 2 tasks `seed-data` wrote before `api` even started!).
- `log-shipper` logs print lines containing **`[taskpulse-api v1.0]`** — streamed live from `api.log` with zero code changes to Python!

---

## Part 2: DaemonSets — One Agent on Every Worker Node *(~25 min)*

> [!NOTE]
> **Vocabulary Box — DaemonSets & Node Placement**
> - **DaemonSet (`ds`, `apps/v1`)** — A Kubernetes workload controller that guarantees **exactly one copy of a Pod runs on every eligible node** in the cluster — and automatically launches a copy onto any new node added later.
> - **`selector.matchLabels` & `spec.template`** — The two core sections of almost every Kubernetes controller:
>   - **`spec.selector.matchLabels`** tells the controller *"which Pods belong to me."*
>   - **`spec.template`** is the blueprint for every Pod the controller creates.
>   - **Golden rule:** Every label in `spec.selector.matchLabels` **MUST** also appear inside `spec.template.metadata.labels` (or the API server rejects the manifest!).
> - **Control-Plane Taint & Toleration** — A **taint** (like `node-role.kubernetes.io/control-plane:NoSchedule`) is a "keep regular workloads off this node" rule on the control-plane node; a **toleration** is a matching pass on a Pod allowing it there. Standard DaemonSets omit that toleration, so they skip the control-plane node and run on every **worker** node.
> - **Deployment** — A controller that maintains a fixed count of identical Pod `replicas` (covered in depth in Module 04 — mentioned here only because `kubectl create deployment --dry-run=client -o yaml` is a handy trick to scaffold a DaemonSet fast!).

### Deep Dive: Why DaemonSets Exist

Imagine you want a log collector (Fluent Bit), a network plugin (Calico), or a hardware metrics exporter (Prometheus Node Exporter) running on **every single Linux node** in your cluster. If you used a regular Deployment with `replicas: 2`, Kubernetes might accidentally put *both* Pods on Worker 1 and leave Worker 2 unmonitored — and if you scaled the cluster to 10 nodes tomorrow, you'd still only have 2 Pods!

A **DaemonSet** (`apiVersion: apps/v1`) solves this automatically: **1 Pod per eligible node**, forever. (You can actually see the cluster's built-in system DaemonSets right now with `kubectl -n kube-system get ds`!)

> **Before You Run It — Predict!**
> Our `kind` cluster has **3 nodes** (`ckad-lab-control-plane`, `ckad-lab-worker`, `ckad-lab-worker2`). When you deploy a standard DaemonSet without any special tolerations, how many Pods will Kubernetes schedule: **2** or **3**? Make your bet!

### Annotated Worked Example: Complete DaemonSet YAML for `disk-watcher`

Notice the clean structure of a DaemonSet — look how `spec.selector.matchLabels` matches `spec.template.metadata.labels` verbatim:

```yaml
apiVersion: apps/v1             # Controllers like DaemonSet & Deployment live in `apps/v1`!
kind: DaemonSet                 # Object type (short CLI name: `ds`)
metadata:
  name: disk-watcher            # Name of the DaemonSet
  namespace: demo-ns
spec:
  selector:                     # Rule identifying which Pods this DaemonSet owns
    matchLabels:
      app: disk-watcher         # <-- MUST match `template.metadata.labels` below!
  template:                     # Blueprint for the Pod stamped onto each worker node
    metadata:
      labels:
        app: disk-watcher       # <-- Matches selector.matchLabels above!
    spec:
      containers:
        - name: watcher
          image: busybox:1.36
          imagePullPolicy: IfNotPresent
          command:
            - sh
            - -c
            - "while true; do df -h /; sleep 60; done"
```

> **Exam Speed Trick (Remember for CKAD!):** There is no `kubectl create daemonset` command! On the exam, if you don't have a starter template, run `kubectl create deployment node-monitor --image=busybox:1.36 --dry-run=client -o yaml > ds.yaml`, change `kind: Deployment` → `kind: DaemonSet`, delete `replicas:` and `strategy:`, and add your `command:`. Done in 10 seconds!

---

### Mission 2: Step-by-Step Guide — Deploy DaemonSet `node-monitor`

Let's deploy **`node-monitor`** in namespace **`ckad-m03`** using `starter/daemonset.yaml.starter`!

#### Step 1: Copy the starter template and open it

```bash
cd ~/ckad-lab/modules/03-multi-container-and-batch
cp starter/daemonset.yaml.starter daemonset.yaml
nano daemonset.yaml
```

#### Step 2: Fill in the 3 `# TODO` sections in `daemonset.yaml`

Using `disk-watcher` above as your guide:
1. **Under `# TODO 1` (`spec.selector.matchLabels:`):** add `app: node-monitor` (indented 6 spaces).
2. **Under `# TODO 2` (`spec.template.metadata.labels:`):** add the **exact same label** `app: node-monitor` (indented 8 spaces).
3. **Under `# TODO 3` (`command:`):** run the infinite heartbeat loop using a 3-item YAML list:
   ```yaml
          command:
            - sh
            - -c
            - "while true; do echo node-ok; sleep 30; done"
   ```

<details>
<summary>Double-check your complete daemonset.yaml</summary>

```yaml
apiVersion: apps/v1
kind: DaemonSet
metadata:
  name: node-monitor
  namespace: ckad-m03
spec:
  selector:
    matchLabels:
      app: node-monitor
  template:
    metadata:
      labels:
        app: node-monitor
    spec:
      containers:
        - name: monitor
          image: busybox:1.36
          imagePullPolicy: IfNotPresent
          command:
            - sh
            - -c
            - "while true; do echo node-ok; sleep 30; done"
```

</details>

Save and close `daemonset.yaml`.

#### Step 3: Apply and verify one Pod landed on each worker node

```bash
kubectl apply -f daemonset.yaml
kubectl -n ckad-m03 get ds node-monitor
kubectl -n ckad-m03 get pods -l app=node-monitor -o wide
```

**What healthy output looks like:**
- `get ds` shows **`DESIRED: 2, CURRENT: 2, READY: 2`**.
- `get pods -o wide` shows **2 Pods** (one on `ckad-lab-worker` and one on `ckad-lab-worker2`)!
- *(Did you predict **2**? Spot on — `ckad-lab-control-plane` carries a `NoSchedule` taint so the DaemonSet automatically skipped it and covered both worker nodes!)*

---

## Part 3: Jobs — Reliable, Finite Batch Processing *(~25 min)*

> [!NOTE]
> **Vocabulary Box — Batch Jobs & Completion Knobs**
> - **Job (`batch/v1`)** — A Kubernetes controller for finite, run-to-completion tasks (migrations, data crunching, report generation). Unlike a bare one-shot Pod, a Job automatically launches replacement Pods if a container or node crashes until the required number of successful completions finish (`exit 0`).
> - **`completions`** — Total number of Pods that must finish cleanly (`exit 0`) before the Job is marked `Complete` (default: `1`).
> - **`parallelism`** — Maximum number of Job Pods allowed to run at the same time (default: `1`).
> - **`backoffLimit`** — Maximum number of failed Pod attempts Kubernetes allows before giving up and marking the Job `Failed` (default: `6`).
> - **`activeDeadlineSeconds`** — Optional hard wall-clock timeout (in seconds) for the entire Job; if exceeded, Kubernetes terminates all running Job Pods.
> - **`ttlSecondsAfterFinished`** — Optional auto-cleanup timer telling Kubernetes to delete the finished Job and its Pods `N` seconds after completion.
> - **`-w` (`--watch`)** — A `kubectl get` flag that streams live status updates as objects change (press `Ctrl+C` to stop watching).

### Deep Dive: Bare One-Shot Pod vs. Managed `Job`

In Module 01, we created a standalone one-shot Pod (`taskpulse-check`). What happens if the worker node running that Pod reboots halfway through? **Nothing** — a standalone Pod is gone forever and your batch task never completes.

A **Job** (`apiVersion: batch/v1`) fixes that. Think of hiring a moving crew to carry **4 boxes** (`completions: 4`) with **2 movers working side by side** (`parallelism: 2`):
- At `t = 0s`, Kubernetes launches **2 Pods** simultaneously.
- As soon as those 2 Pods finish (`exit 0`), `COMPLETIONS` reads `2/4`, and Kubernetes immediately launches the next **2 Pods**.
- Once all 4 finish (`exit 0`), `COMPLETIONS` reads **`4/4`**, the Job status becomes `Complete`, and Kubernetes stops launching Pods!

**Two critical YAML rules for Jobs:**
1. **Where the knobs live:** `completions`, `parallelism`, and `backoffLimit` belong directly under **`spec:`** (siblings of `template:`), **NOT** inside `template.spec:`!
2. **Valid `restartPolicy` values:** A Job's Pod template can **NEVER** use `restartPolicy: Always` (because a Job's entire goal is to finish and stop!).

```yaml
❌ Broken — kube-apiserver immediately rejects a Job with restartPolicy: Always!
  template:
    spec:
      restartPolicy: Always

✅ Fixed — Jobs MUST use restartPolicy: Never (create a new Pod on retry) or OnFailure (restart container in place)
  template:
    spec:
      restartPolicy: Never
```

### Annotated Worked Example: Parallel Job YAML for `demo-cruncher`

```yaml
apiVersion: batch/v1            # Batch controllers (Job & CronJob) live in `batch/v1`!
kind: Job                       # Object type
metadata:
  name: demo-cruncher
  namespace: demo-ns
spec:
  completions: 6                # Total successful exits (`exit 0`) required -> sibling of `template:`!
  parallelism: 2                # Run up to 2 Pods concurrently -> sibling of `template:`!
  backoffLimit: 4               # Stop retrying after 4 failed attempts
  template:                     # Blueprint for each worker Pod stamped out by the Job
    spec:
      restartPolicy: Never      # REQUIRED for Jobs (Never or OnFailure; NEVER Always!)
      containers:
        - name: cruncher
          image: demo-cli:1.0
          imagePullPolicy: IfNotPresent
          args:
            - "--action=crunch"
            - "--delay=1"
```

---

### Mission 3: Step-by-Step Guide — Run Parallel Batch Job `taskpulse-batch`

Let's run **`taskpulse-batch`** in namespace **`ckad-m03`** with **`completions: 4`**, **`parallelism: 2`**, and **`backoffLimit: 3`**!

#### Step 1: Copy the starter Job template and open it

```bash
cd ~/ckad-lab/modules/03-multi-container-and-batch
cp starter/job.yaml.starter job.yaml
nano job.yaml
```
*(CKAD Speed Tip: You can also scaffold a Job from scratch with `kubectl -n ckad-m03 create job taskpulse-batch --image=taskpulse-worker:1.0 --dry-run=client -o yaml -- --mode=process --sleep=1 > job.yaml` and then add `completions`, `parallelism`, `backoffLimit`, and `imagePullPolicy`!)*

#### Step 2: Fill in the 3 `# TODO` sections in `job.yaml`

1. **Under `# TODO 1` (directly under `spec:`, indented 2 spaces — sibling of `template:`):**
   ```yaml
     completions: 4
     parallelism: 2
     backoffLimit: 3
   ```
2. **Under `# TODO 2` (under `template.spec:`, indented 6 spaces):**
   ```yaml
         restartPolicy: Never
   ```
3. **Under `# TODO 3` (under `containers[0].args:`, indented 12 spaces):**
   ```yaml
             - "--mode=process"
             - "--sleep=1"
   ```

<details>
<summary>Double-check your complete job.yaml</summary>

```yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: taskpulse-batch
  namespace: ckad-m03
spec:
  completions: 4
  parallelism: 2
  backoffLimit: 3
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: worker
          image: taskpulse-worker:1.0
          imagePullPolicy: IfNotPresent
          args:
            - "--mode=process"
            - "--sleep=1"
```

</details>

Save and close `job.yaml`.

#### Step 3: Apply `job.yaml` and watch the 2-at-a-time completions live!

```bash
kubectl apply -f job.yaml
kubectl -n ckad-m03 get job taskpulse-batch -w
```
*(Watch `COMPLETIONS` tick `0/4` → `2/4` → `4/4` over ~5 seconds, then press `Ctrl+C`!)*

#### Watch What's Happening Under the Hood

Inspect all 4 completed Pods and read the Job's logs directly with `logs job/...`:

```bash
kubectl -n ckad-m03 get pods -l job-name=taskpulse-batch
kubectl -n ckad-m03 logs job/taskpulse-batch
```

**What healthy output looks like:**
- `get pods` lists **4** Pods named `taskpulse-batch-<random>`, all with `STATUS: Completed` and `RESTARTS: 0`.
- `logs job/taskpulse-batch` prints `Batch item processed successfully.`

---

## Part 4: CronJobs — A Recurring Calendar Alarm for Jobs *(~25 min)*

> [!NOTE]
> **Vocabulary Box — CronJobs & Scheduling Controls**
> - **CronJob (`cj`, `batch/v1`)** — A Kubernetes controller that automatically creates a fresh `Job` on a repeating Linux cron schedule.
> - **Cron Schedule (`* * * * *`)** — A 5-field time expression (`minute  hour  day-of-month  month  day-of-week`). For example, `"*/5 * * * *"` means *"every 5 minutes"* (at `:00`, `:05`, `:10`, ...).
> - **`jobTemplate`** — Inside a CronJob, the nested blueprint of the `Job` to stamp out on each schedule tick (which itself contains `spec.template` for the Pod!).
> - **`concurrencyPolicy`** — Controls what Kubernetes does if a new schedule tick arrives while the previous Job is *still running*:
>   - `Allow` *(default)* — let both Jobs run at the same time (overlap).
>   - **`Forbid`** — skip the new tick until the previous Job finishes (prevents duplicate overlapping runs!).
>   - `Replace` — cancel the currently running Job and start a brand-new one.
> - **`successfulJobsHistoryLimit` / `failedJobsHistoryLimit`** — How many finished (succeeded or failed) Jobs Kubernetes retains so you can inspect their logs before auto-deleting older ones (defaults: `3` and `1`).
> - **`startingDeadlineSeconds`** — Optional CronJob safety window (in seconds) specifying how late a missed scheduled run may still start before Kubernetes skips it.
> - **`--from=cronjob/<name>`** — A `kubectl create job` flag that immediately triggers a one-off manual Job from an existing CronJob's `jobTemplate` — lets you test a CronJob right now without waiting for the clock!

### Deep Dive: Cron Schedule Syntax & The "Russian Nesting Doll" Structure

First, why use a Kubernetes **CronJob** instead of installing Linux `cron` inside your `taskpulse-api` container? Because if you scale `taskpulse-api` to 3 replicas tomorrow, Linux `cron` inside the container would fire **3 times simultaneously** and send triple reports! A Kubernetes `CronJob` runs independently on a single cluster schedule.

#### Quick 5-Field Cron Reference

```text
  ┌───────────── minute (0 - 59)        e.g. */5 = every 5 minutes
  │ ┌───────────── hour (0 - 23)        e.g. 2   = 2:00 AM
  │ │ ┌───────────── day of month (1 - 31)
  │ │ │ ┌───────────── month (1 - 12)
  │ │ │ │ ┌───────────── day of week (0 - 6, Sunday = 0)
  │ │ │ │ │
  * * * * *
```
- `"*/5 * * * *"` → Every 5 minutes (always quote it in YAML because `*` is a special character in YAML!).
- `"0 2 * * *"` → Every day at 02:00 UTC.
- `"30 9 * * 1"` → Every Monday at 09:30 UTC.

> **Exam Trap — Minute vs. Hour Column (`* */2` vs. `*/2`):**
> A classic under-pressure mistake is putting `*/2` in the *second* (hour) field while leaving `*` in the *first* (minute) field — which accidentally launches a brand-new Job **every single minute** during hours 0, 2, 4, 6, …!
> ```yaml
> ❌ Broken — runs EVERY MINUTE (60 times/hour!) during even hours (00:00..00:59, 02:00..02:59...)
> schedule: "* */2 * * *"
>
> ✅ Fixed — runs every 2 minutes (put */2 in field 1 = minute!)
> schedule: "*/2 * * * *"
>
> ✅ Fixed — runs once every 2 hours at :00 (pin minute to 0!)
> schedule: "0 */2 * * *"
> ```

#### Understanding CronJob's 3-Layer Nesting ("Russian Nesting Dolls")

A CronJob creates a **Job**, which creates a **Pod** — so its YAML has three nested `spec:` layers. Once you see this visual, it's easy to keep straight:

```text
  CronJob   (spec: schedule, concurrencyPolicy, startingDeadlineSeconds, successfulJobsHistoryLimit, failedJobsHistoryLimit)
     └── jobTemplate   (spec: Job settings like backoffLimit, activeDeadlineSeconds)
            └── template   (spec: Pod restartPolicy + containers[])
```

#### Safety Deadlines: `activeDeadlineSeconds` & `startingDeadlineSeconds`

Two deadline knobs show up frequently on the CKAD exam — notice *which* `spec:` layer each one lives in:
- **`startingDeadlineSeconds`** *(on CronJob `spec:`)* — If a scheduled run is delayed (for example, controller downtime or `Forbid` overlap), this sets the max number of seconds after the scheduled time that the CronJob will still launch it; past this window, the missed run is skipped.
- **`activeDeadlineSeconds`** *(on `jobTemplate.spec:` or a standalone Job `spec:`)* — Hard wall-clock timeout for a running Job. If a buggy or runaway container hangs and never exits on its own, Kubernetes forcibly terminates the Job's Pods and marks the Job `Failed` (`DeadlineExceeded`) once this timer expires!

```yaml
spec:
  schedule: "*/2 * * * *"
  startingDeadlineSeconds: 30    # Skip a missed scheduled tick if >30s late (CronJob level)
  jobTemplate:
    spec:
      activeDeadlineSeconds: 60  # Hard timeout: kill any runaway Job container after 60s! (Job level)
```

### Annotated Worked Example: Complete CronJob YAML for `demo-digest`

```yaml
apiVersion: batch/v1
kind: CronJob
metadata:
  name: demo-digest
  namespace: demo-ns
spec:
  schedule: "*/10 * * * *"      # Always wrap cron strings containing `*` in quotes!
  successfulJobsHistoryLimit: 2 # Keep the last 2 completed Jobs for log review
  failedJobsHistoryLimit: 1     # Keep the last 1 failed Job
  concurrencyPolicy: Forbid     # Never overlap two digests if one runs slowly
  jobTemplate:                  # Outer doll -> Job blueprint
    spec:
      template:                 # Middle doll -> Pod blueprint
        spec:
          restartPolicy: OnFailure  # Inner doll -> Pod spec (OnFailure or Never)
          containers:
            - name: digest
              image: demo-cli:1.0
              imagePullPolicy: IfNotPresent
              args:
                - "--action=digest"
```

> **Before You Run It — Predict!**
> Imagine you're in the CKAD exam and just created a CronJob scheduled for every 5 minutes (`*/5 * * * *`). You only have 4 minutes left on the exam clock — do you have to sit around waiting for the next 5-minute mark to prove your container works? How can you trigger a single manual test run *right now*?

---

### Mission 4: Step-by-Step Guide — Create CronJob `taskpulse-reporter`

Let's create **`taskpulse-reporter`** in namespace **`ckad-m03`** using `starter/cronjob.yaml.starter`!

#### Step 1: Copy the starter CronJob template and open it

```bash
cd ~/ckad-lab/modules/03-multi-container-and-batch
cp starter/cronjob.yaml.starter cronjob.yaml
nano cronjob.yaml
```
*(CKAD Speed Tip: You can also scaffold with `kubectl -n ckad-m03 create cronjob taskpulse-reporter --image=taskpulse-worker:1.0 --schedule="*/5 * * * *" --dry-run=client -o yaml -- --mode=report > cronjob.yaml`, then add the 3 history/concurrency lines and `imagePullPolicy`!)*

#### Step 2: Fill in the 3 `# TODO` sections in `cronjob.yaml`

1. **Under `# TODO 1` & `# TODO 2` (directly under `spec:`, indented 2 spaces — siblings of `jobTemplate:`):**
   ```yaml
     schedule: "*/5 * * * *"
     successfulJobsHistoryLimit: 2
     failedJobsHistoryLimit: 1
     concurrencyPolicy: Forbid
   ```
2. **Under `# TODO 3` (inside `containers[0].args:`, indented 16 spaces):**
   ```yaml
                   - "--mode=report"
   ```

<details>
<summary>Double-check your complete cronjob.yaml</summary>

```yaml
apiVersion: batch/v1
kind: CronJob
metadata:
  name: taskpulse-reporter
  namespace: ckad-m03
spec:
  schedule: "*/5 * * * *"
  successfulJobsHistoryLimit: 2
  failedJobsHistoryLimit: 1
  concurrencyPolicy: Forbid
  jobTemplate:
    spec:
      template:
        spec:
          restartPolicy: OnFailure
          containers:
            - name: reporter
              image: taskpulse-worker:1.0
              imagePullPolicy: IfNotPresent
              args:
                - "--mode=report"
```

</details>

Save and close `cronjob.yaml`.

#### Step 3: Apply `cronjob.yaml` and test it immediately with `--from=cronjob/...`!

Never wait 5 minutes to test a CronJob — use **`kubectl create job <name> --from=cronjob/<cronjob-name>`** to trigger an instant one-off run right now:

```bash
# 1. Create the CronJob
kubectl apply -f cronjob.yaml

# 2. Verify its schedule and policy
kubectl -n ckad-m03 get cronjob taskpulse-reporter
kubectl -n ckad-m03 describe cronjob taskpulse-reporter

# 3. Trigger an immediate manual test Job from the CronJob template!
kubectl -n ckad-m03 create job manual-report --from=cronjob/taskpulse-reporter
sleep 3
kubectl -n ckad-m03 logs job/manual-report
```

**What healthy output looks like:**
- `get cronjob` shows `NAME: taskpulse-reporter`, `SCHEDULE: */5 * * * *`, `SUSPEND: False`.
- `logs job/manual-report` prints `Scheduled summary report: 0 tasks currently recorded in /data/tasks.json.` — proving your CronJob's `jobTemplate` runs cleanly without waiting a single minute!

---

## Verify & Lock It In *(~10 min)*

Run the automated verifier (it verifies `seed-data`, `api`, `log-shipper` — native OR classic! — 2 seeded tasks, shipped logs, DaemonSet across workers, 4/4 Job completions, and all CronJob settings):

```bash
cd ~/ckad-lab/modules/03-multi-container-and-batch
./verify.sh
```

Once every check is green, review [solution/solution.md](solution/solution.md) to compare classic vs. native sidecar YAML and exam scaffolding commands.

### Teach It Back (Quick Active Recall)

1. **You attach a classic `log-shipper` sidecar (in `spec.containers`) to a batch `Job` Pod. The main batch worker exits `0` after 10 seconds, yet the Job stays `Running` forever and never reaches `Complete`. Why — and what modern Kubernetes feature fixes it?**
   <details><summary>Check your explanation</summary>
   A Job only completes when <em>all</em> regular containers in <code>spec.containers</code> terminate, and <code>tail -f</code> runs forever. Switching <code>log-shipper</code> to a <strong>Kubernetes Native Sidecar</strong> (moving it into <code>spec.initContainers</code> with <code>restartPolicy: Always</code>) starts it before the main container and automatically terminates it once the main container exits!
   </details>

2. **A `busybox` log-shipper sidecar shares an `emptyDir` volume with a non-root Python API (UID `1000`). Both containers start, but the Python API crashes with `Permission denied` trying to append to `api.log`. What happened?**
   <details><summary>Check your explanation</summary>
   <code>busybox</code> defaults to root (UID <code>0</code>) and ran <code>touch api.log</code> first, creating a <code>root:root</code> file that UID <code>1000</code> couldn't write to. Setting Pod-level <code>securityContext</code> (<code>runAsUser: 1000</code>, <code>runAsGroup: 1000</code>, <code>fsGroup: 1000</code>) keeps all containers on the same UID/GID.
   </details>

3. **Your team runs a slow 8-minute database backup CronJob scheduled every 5 minutes (`*/5 * * * *`). You must make sure two backups never overlap, without killing an in-progress backup. Which `concurrencyPolicy` do you pick?**
   <details><summary>Check your explanation</summary>
   <code>concurrencyPolicy: Forbid</code> — if the previous backup Job is still running when the next 5-minute tick arrives, Kubernetes skips the new run rather than overlapping (<code>Allow</code>) or canceling the running backup (<code>Replace</code>).
   </details>

**Up next →** Standalone Pods die permanently if a worker node fails, and updating them means downtime. In **Module 04**, we graduate to **Deployments** — self-healing replicas, zero-downtime rolling updates, instant rollbacks, and Canary releases.
