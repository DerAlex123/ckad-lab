# Module 05 — Observability, Health Probes, Debugging & API Deprecations

> Namespace: `ckad-m05` · ⏱ Estimated Duration: **~2h 30m** · CKAD: Application Observability and Maintenance (15%) · Reference: [Plain-English Glossary](../../docs/glossary.md)

## The Problem Today *(~5 min)*

In **Module 04**, you rolled out TaskPulse v2.0 with zero-downtime strategies — *or so it looked*. Right now, Kubernetes only checks whether each container's main Linux process (`PID 1`) is still alive. If TaskPulse takes 3 seconds to warm up its cache, Kubernetes sends user traffic too early; if a bug deadlocks the web server while `PID 1` stays in `ps aux`, Kubernetes happily keeps routing users into a black hole!

To make matters worse, your pager just went off: four broken Pods are failing in `ckad-m05`, leadership wants live CPU/memory snapshots plus startup logs, and a legacy `CronJob` manifest from an older cluster refuses to apply. Today you put on your on-call doctor coat.

### Spin Up Your Lab First

Seed `ckad-m05` with the four broken Pods, wait ~8 seconds for their symptoms to show up, and take a first look:

```bash
cd ~/ckad-lab/modules/05-observability-and-debug
./setup.sh
sleep 8
kubectl -n ckad-m05 get pods
```

Leave those four patients in the waiting room for a few minutes — first, let's teach Kubernetes how to actually check TaskPulse's pulse.

---

## Part 1: The Three Health Probes — Oven, Open Sign & Pulse Check *(~45 min)*

> [!NOTE]
> **Vocabulary Box — New Terms in Part 1**
> - **Probe** — An automated health check that `kubelet` (the agent running on every node) sends to a container to see if it has booted, can take traffic, or needs a restart.
> - **`startupProbe`** — A one-time warm-up check for slow-starting apps; it pauses readiness and liveness checks until it passes once (or restarts the container if it runs out of tries).
> - **`readinessProbe`** — A continuous check asking *"can you serve users right now?"*; if it fails, Kubernetes pulls the Pod out of Service traffic **without** restarting it.
> - **`livenessProbe`** — A continuous check asking *"are you frozen or deadlocked?"*; if it fails repeatedly, Kubernetes kills and restarts the container.
> - **`httpGet` / `tcpSocket` / `exec`** — The three probe mechanisms: make an HTTP request expecting status `200–399` (`httpGet`), open a TCP port (`tcpSocket`), or run a command inside the container expecting exit code `0` (`exec`).
> - **`initialDelaySeconds`** — How many seconds `kubelet` waits after container start before running the very first probe check.
> - **`periodSeconds`** — How often (in seconds) `kubelet` repeats a probe check (default: `10`).
> - **`failureThreshold`** — How many failed checks in a row trigger action (marking the Pod unready or restarting the container; default: `3`).
> - **`timeoutSeconds`** — How many seconds `kubelet` waits for one probe check to reply before counting it as failed (default: `1`).
> - **HTTP `200` / `500` / `503`** — Standard web response codes: `200 OK` (healthy), `500 Internal Server Error` (app crashed/broken), and `503 Service Unavailable` (app is alive but temporarily not ready for traffic).
>
> *Need a refresher on earlier terms? Check the [Plain-English Glossary](../../docs/glossary.md).*

### How `kubelet` Executes Probes on Independent Timers

Just because a Linux process (`PID 1`) hasn't exited doesn't mean the app is healthy — it might still be loading a 2 GB machine-learning model, waiting for a database connection pool to recover, or stuck in an infinite deadlock.

To see *inside* your app's health, **`kubelet`** (the node agent running directly on each worker machine) executes up to **three independent probes** against your container on their own timers:

1. **`startupProbe`** — *"Is the oven warmed up yet?"*
   - Runs **first** when a container starts and **completely suppresses both `readinessProbe` and `livenessProbe`** until it succeeds **once**.
   - Total maximum warm-up runway = `initialDelaySeconds + (failureThreshold × periodSeconds)`. For example, `periodSeconds: 2` and `failureThreshold: 15` gives an app up to **30 seconds** to boot, while a fast 3-second boot hands off immediately on second 4!
   - If it fails `failureThreshold` times in a row, `kubelet` kills and restarts the container. Once it passes **once**, `startupProbe` retires permanently for that container's lifetime and active monitoring begins.
2. **`readinessProbe`** — *"Are you taking orders right now?"*
   - Runs continuously on its own `periodSeconds` timer after startup completes.
   - **What happens when it fails `failureThreshold` times in a row:** `kubelet` flips the Pod's `Ready` condition to `False` (`READY 0/1`). The **`EndpointSlice` controller** immediately marks that Pod's IP as `ready: false`, and **`kube-proxy`** stops sending new Service traffic to it. **Crucial:** `kubelet` does **NOT** restart the container! It gives the app breathing room to finish draining or reconnect to a database. As soon as the probe passes again (`successThreshold`, default `1`), its IP is restored to `EndpointSlices` and traffic resumes.
   - **Bonus:** Rolling updates (Module 04!) rely directly on `readinessProbe` to decide when a newly created Pod is truly healthy before killing an old Pod.
3. **`livenessProbe`** — *"Are you frozen solid and need a reboot?"*
   - Runs continuously on its own independent `periodSeconds` timer after startup completes.
   - **What happens when it fails `failureThreshold` times in a row:** `kubelet` assumes the process is deadlocked/unrecoverable, sends `SIGTERM` (followed by `SIGKILL` after `terminationGracePeriodSeconds`), and **restarts the container** (`RESTARTS +1`).

```mermaid
flowchart LR
    START["Container Starts"] --> SP{"startupProbe<br/>(blocks others until<br/>1st success)"}
    SP -- "fails > threshold" --> K1["Kubelet kills &<br/>restarts container"]
    SP -- "succeeds once" --> ACT["Active Monitoring<br/>(independent timers)"]
    ACT --> RP{"readinessProbe<br/>(continuous)"}
    ACT --> LP{"livenessProbe<br/>(continuous)"}
    RP -- "fails" --> OFF["Ready=False<br/>Pulled from EndpointSlice<br/>(NO restart!)"]
    RP -- "recovers" --> ON["Ready=True<br/>Back in EndpointSlice"]
    LP -- "fails > threshold" --> K2["Kubelet kills &<br/>restarts container<br/>(RESTARTS +1)"]
```

#### The Three Probe Handlers

Every probe picks one of three mechanisms to test your container:

| Handler | How `kubelet` Checks It | Passes When… | Best Used For |
| :--- | :--- | :--- | :--- |
| **`httpGet`** | Sends an HTTP `GET` request to `<podIP>:<port><path>` | HTTP status code is **`200–399`** | Web servers & REST APIs (like TaskPulse!) |
| **`tcpSocket`** | Attempts to open a TCP connection on `<podIP>:<port>` | TCP handshake succeeds | Databases, caches, Redis, gRPC/raw sockets |
| **`exec`** | Runs a shell/binary command inside the container | Command exits with code **`0`** | Worker processes, file checks (`cat /tmp/healthy`), custom CLI checks |

> **Exam Trap — Swapping `/readyz` and `/healthz` (or Abusing `initialDelaySeconds`):**
> ```yaml
> # ❌ Broken: Pointing livenessProbe at /readyz KILLS a healthy Pod just because
> #    it's temporarily draining traffic or waiting on a dependency!
> #    (And setting initialDelaySeconds: 120 instead of a startupProbe leaves
> #    fast-booting apps unprotected for 2 full minutes.)
> livenessProbe:
>   httpGet:
>     path: /readyz
>     port: 8080
>
> # ✅ Fixed: /readyz guards startup + traffic readiness; /healthz guards liveness
> startupProbe:   { httpGet: { path: /readyz,  port: 8080 }, periodSeconds: 2, failureThreshold: 15 }
> readinessProbe: { httpGet: { path: /readyz,  port: 8080 }, periodSeconds: 3, failureThreshold: 2 }
> livenessProbe:  { httpGet: { path: /healthz, port: 8080 }, periodSeconds: 5, failureThreshold: 3 }
> ```

> **Before You Run It — Predict!**
> TaskPulse has two built-in chaos endpoints: `POST /admin/unready` (makes `/readyz` return `503`) and `POST /admin/fail-health` (makes `/healthz` return `500`).
> **When you hit each one on a live Pod, which one restarts the container (`RESTARTS +1`), and which one silently pulls it from traffic (`READY 0/1`, `RESTARTS 0`)?**
> Hold your guess — you're about to trigger both in Mission 1!

---

### Worked Example (Read This First!): Annotated Probed Deployment

Study this complete, line-by-line annotated Deployment for a parallel demo app **`demo-api`**. Notice how `startupProbe`, `readinessProbe`, and `livenessProbe` sit at the exact same indentation level as `image:`, `env:`, and `ports:` inside the container entry:

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: demo-api
  namespace: default
spec:
  replicas: 2
  selector:
    matchLabels:
      app: demo-api
  template:
    metadata:
      labels:
        app: demo-api
    spec:
      containers:
        - name: web
          image: demo-api:1.0
          imagePullPolicy: IfNotPresent
          env:
            - name: WARMUP_SECONDS
              value: "5"                   # <-- Env var values MUST be quoted strings!
          ports:
            - containerPort: 8080
          startupProbe:                    # <-- Runs FIRST; pauses readiness & liveness until 1st pass
            httpGet:                       # <-- Probe mechanism: HTTP GET request
              path: /readyz                # <-- URL path inside container
              port: 8080                   # <-- Container port to hit
            periodSeconds: 2               # <-- Check every 2 seconds
            failureThreshold: 15           # <-- Max warm-up runway: 15 * 2s = 30 seconds!
          readinessProbe:                  # <-- Runs continuously after startup; controls traffic!
            httpGet:
              path: /readyz
              port: 8080
            periodSeconds: 3               # <-- Check every 3 seconds
            failureThreshold: 2            # <-- 2 failures (6s) -> Ready=False (NO restart!)
          livenessProbe:                   # <-- Runs continuously after startup; detects deadlocks!
            httpGet:
              path: /healthz               # <-- Distinct endpoint from /readyz!
              port: 8080
            periodSeconds: 5               # <-- Check every 5 seconds
            failureThreshold: 3            # <-- 3 failures (15s) -> kubelet restarts container!
```

*(Bonus syntax reference — what an `exec` probe looks like if you ever see one on the exam:)*
```yaml
          readinessProbe:
            exec:
              command: ["cat", "/tmp/ready"]   # <-- Passes iff exit code is 0
            periodSeconds: 5
```

---

### Mission 1: Configure All Three Probes on `taskpulse-probed`

Here is what `verify.sh` checks for Mission 1 in namespace **`ckad-m05`**:
- Deployment **`taskpulse-probed`** exists with **`2`** Ready replicas
- Environment variable **`STARTUP_DELAY_SEC: "3"`** (simulates a 3-second warm-up where `/readyz` returns HTTP `503`)
- All three probes targeting port **`8080`**:
  - **`startupProbe`**: `httpGet` → **`/readyz`**
  - **`readinessProbe`**: `httpGet` → **`/readyz`**
  - **`livenessProbe`**: `httpGet` → **`/healthz`**

Follow these steps in order:

#### Step 1 — Copy and Inspect the Starter Skeleton

```bash
cp starter/taskpulse-probed-todo.yaml taskpulse-probed.yaml
cat taskpulse-probed.yaml
```

Notice `starter/taskpulse-probed-todo.yaml` already has `replicas: 2`, `image: taskpulse-api:1.0`, `STARTUP_DELAY_SEC: "3"`, and `containerPort: 8080` wired up — you just need to add the three probe blocks right below `ports:`!

#### Step 2 — Add All Three Probes to `taskpulse-probed.yaml`

Edit `taskpulse-probed.yaml` so the container block includes `startupProbe`, `readinessProbe`, and `livenessProbe` aligned directly under `ports:` (10 spaces of indentation):

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: taskpulse-probed
  namespace: ckad-m05
spec:
  replicas: 2
  selector:
    matchLabels:
      app: taskpulse-probed
  template:
    metadata:
      labels:
        app: taskpulse-probed
    spec:
      containers:
        - name: api
          image: taskpulse-api:1.0
          imagePullPolicy: IfNotPresent
          env:
            - name: STARTUP_DELAY_SEC
              value: "3"
          ports:
            - containerPort: 8080
          startupProbe:
            httpGet:
              path: /readyz
              port: 8080
            periodSeconds: 2
            failureThreshold: 15
          readinessProbe:
            httpGet:
              path: /readyz
              port: 8080
            periodSeconds: 3
            failureThreshold: 2
          livenessProbe:
            httpGet:
              path: /healthz
              port: 8080
            periodSeconds: 5
            failureThreshold: 3
```

#### Step 3 — Apply & Watch the 3-Second Warm-Up Live

```bash
kubectl apply -f taskpulse-probed.yaml
kubectl -n ckad-m05 get pods -l app=taskpulse-probed -w
```

Watch the `READY` column for ~4 seconds: both Pods start at `0/1 Running` while `/readyz` returns `503` during the 3-second warm-up, then smoothly flip to **`1/1 Running`** with **`0` restarts**! Press `Ctrl+C` once both Pods show `1/1`.

#### Step 4 — Watch What's Happening Under the Hood (Live Chaos Test!)

Now test your prediction live on one of the two Pods:

```bash
kubectl -n ckad-m05 describe deploy taskpulse-probed | grep -A2 -E "Liveness|Readiness|Startup"
POD=$(kubectl -n ckad-m05 get pod -l app=taskpulse-probed -o jsonpath='{.items[0].metadata.name}')

# 1) Trip readiness -> watch READY drop 1/1 -> 0/1 while RESTARTS stays 0! (Ctrl+C once 0/1)
kubectl -n ckad-m05 exec "$POD" -- python3 -c "import urllib.request; print(urllib.request.urlopen(urllib.request.Request('http://127.0.0.1:8080/admin/unready', method='POST')).read().decode())"
kubectl -n ckad-m05 get pod "$POD" -w

# Restore readiness (watch READY return to 1/1 with STILL 0 restarts!):
kubectl -n ckad-m05 exec "$POD" -- python3 -c "import urllib.request; print(urllib.request.urlopen(urllib.request.Request('http://127.0.0.1:8080/admin/ready', method='POST')).read().decode())"

# 2) Trip liveness -> watch kubelet kill & restart the container (RESTARTS +1)! (Ctrl+C once back to 1/1)
kubectl -n ckad-m05 exec "$POD" -- python3 -c "import urllib.request; print(urllib.request.urlopen(urllib.request.Request('http://127.0.0.1:8080/admin/fail-health', method='POST')).read().decode())"
kubectl -n ckad-m05 get pod "$POD" -w

# Read the logs from the container instance that kubelet just killed:
kubectl -n ckad-m05 logs "$POD" --previous
```

#### Your Turn (Small Tweak)

Run `kubectl -n ckad-m05 describe pod "$POD" | tail -n 15` and read the `Events:` table at the bottom. You can literally see `kubelet`'s audit trail showing `Readiness probe failed: HTTP probe failed with statuscode: 503` followed by `Liveness probe failed: HTTP probe failed with statuscode: 500` and `Container api failed liveness probe, will be restarted`!

> **Wait — why didn't `STARTUP_DELAY_SEC=3` cause a restart when `/readyz` returned `503` on second 1?**
> Because `startupProbe` gave the container a 30-second runway (`15 × 2s`) while holding `readinessProbe` and `livenessProbe` back. The instant `/readyz` flipped to `200` at second 3, `startupProbe` retired and active monitoring began!

---

## Part 2: The Doctor's 3-Step Triage — Rescuing 4 Broken Pods *(~50 min)*

> [!NOTE]
> **Vocabulary Box — New Terms in Part 2**
> - **`ImagePullBackOff`** *(and `ErrImagePull`)* — Pod status meaning Kubernetes failed to download the container image (wrong tag, typo, or missing credentials) and is pausing longer between each retry.
> - **`CrashLoopBackOff`** — Pod status meaning the container starts, immediately crashes with a non-zero exit code, and Kubernetes keeps restarting it with growing back-off delays (`10s`, `20s`, `40s`…).
> - **`CreateContainerConfigError`** — Pod status meaning Kubernetes couldn't even create the container because a referenced `ConfigMap`, `Secret`, or key does not exist yet.
> - **`OOMKilled` (Exit Code `137`)** — *Out Of Memory Killed*: the container exceeded its `resources.limits.memory` cap, so the Linux kernel immediately killed it with `SIGKILL` (signal `9` → exit code `128 + 9 = 137`).
> - **`kubectl describe` Events** — The timestamped activity log at the bottom of `kubectl describe pod` showing exactly why scheduling, image pulls, configs, or probes failed.
> - **`kubectl logs --previous` (`-p`)** — Prints logs from the *previous* (already crashed) container instance instead of the freshly restarted one whose logs may still be empty.
> - **Immutable Pod Fields** — Settings on a standalone Pod (like `command`, `env`, or `resources`) that Kubernetes won't let you edit in place — export the YAML, edit it, and recreate the Pod with `kubectl replace --force`.
>
> *Need a refresher on earlier terms? Check the [Plain-English Glossary](../../docs/glossary.md).*

### The Full Pod Startup & Failure State Machine

Every time you create a Pod, Kubernetes walks it through **5 sequential stages**. Knowing *which* stage failed tells you immediately where to look for the root cause:

```text
Stage 1: Scheduling (kube-scheduler)
   └─► Fails if no node has enough CPU/RAM or matching labels/taints
       Symptom: Pending  |  Clue: `describe pod` Events ("0/2 nodes are available...")

Stage 2: Image Pull (kubelet + containerd)
   └─► Fails if image name/tag has a typo or registry credentials are missing
       Symptom: ErrImagePull -> ImagePullBackOff  |  Clue: `describe pod` Events ("Failed to pull image...")

Stage 3: Container Config & Setup (kubelet resolves envFrom/volumes)
   └─► Fails if a referenced ConfigMap, Secret, or key doesn't exist yet
       Symptom: CreateContainerConfigError  |  Clue: `describe pod` Events ('configmap "..." not found')
       Note: kubelet keeps retrying automatically — creating the missing ConfigMap heals it!

Stage 4: Process Launch (container PID 1 runs inside Linux container)
   └─► Fails if command/script is missing, has a syntax error, or throws an unhandled exception
       Symptom: Error -> CrashLoopBackOff (backoff: 10s, 20s, 40s... up to 5m)
       Clue: `kubectl logs <pod> --previous` + Exit Code (e.g., Exit Code 1 or 2)

Stage 5: Runtime Resource Enforcement (Linux kernel cgroups)
   └─► Fails if the process allocates more RAM than `resources.limits.memory`
       Symptom: OOMKilled -> CrashLoopBackOff (Exit Code 137 = 128 + SIGKILL[9])
       Clue: `describe pod` -> `Last State: Terminated -> Reason: OOMKilled, Exit Code: 137`
```

### The Doctor's 3-Step Triage (Under 60 Seconds Every Time)

Whenever a Pod breaks — in this lab, in production, or on the CKAD exam — **never guess blindly**. Run these three commands in order:

```text
1. Check vitals   ──► kubectl -n <ns> get pods -o wide
                      (Read STATUS & RESTARTS to see WHICH stage failed!)

2. Read the chart ──► kubectl -n <ns> describe pod <name>
                      (Read: State, Last State + Reason + Exit Code, and the bottom Events table!)
                      Bonus: kubectl -n <ns> get events --sort-by='.lastTimestamp'

3. Hear the logs  ──► kubectl -n <ns> logs <pod> [-c <container>] --previous
                      (ALWAYS try -p / --previous when RESTARTS > 0 — the current container may still be booting!)
```

### Why Standalone Pod Specs Are Mostly Immutable (Export → Edit → Force-Replace)

When you fix a `Deployment`, editing its `.spec.template` automatically creates brand-new Pods. A **standalone `Pod`** (not owned by a Deployment) is different: Kubernetes treats Pods as disposable cattle, so `kube-apiserver` **locks almost every field** after creation (`command`, `args`, `env`, `resources`, `volumes` cannot be edited in place — only container `image` and a couple of minor fields are mutable!).

So whenever you need to change a standalone Pod's `command` or `resources`, use the **3-step Export → Edit → Force-Replace** pattern:

```bash
# ❌ Broken: kubectl edit pod broken-oom  -->  "pod updates may not change fields other than image..."

# ✅ Fixed: Export the live Pod YAML, edit it, and force-replace (deletes + recreates cleanly!)
kubectl -n ckad-m05 get pod broken-oom -o yaml > fix-oom.yaml
# Edit fix-oom.yaml (change resources / remove bad command, etc.)
kubectl replace --force -f fix-oom.yaml
```

*(Don't worry about all the extra `status:`, `uid:`, and `resourceVersion:` lines that `get pod -o yaml` exports — `kubectl replace --force` deletes the old Pod first and creates a fresh one cleanly, stripping those runtime fields automatically!)*

> **Before You Run It — Predict!**
> One of your four patients, **`broken-config`**, is stuck in `CreateContainerConfigError` because its `ConfigMap` doesn't exist yet.
> **Once you create that missing ConfigMap, do you need to delete and recreate `broken-config`, or will `kubelet` start it automatically?**
> Make your call, then watch it happen in Mission 2!

---

### Worked Example (Read This First!): Reading a `describe pod` Output

Here is what real diagnostic clues look like inside `kubectl describe pod` so you know exactly which lines to scan with your eyes:

```text
Containers:
  worker:
    Image:      my-app:1.0
    State:      Waiting
      Reason:   CrashLoopBackOff          <-- Symptom: container keeps crashing & backing off
    Last State: Terminated
      Reason:   OOMKilled                 <-- ROOT CAUSE! Kernel killed it for exceeding RAM limit!
      Exit Code: 137                      <-- 128 + 9 (SIGKILL from Linux OOM killer)
    Limits:
      memory:   16Mi                      <-- Look right here: tiny 16Mi cap!
...
Events:
  Type     Reason     Message
  ----     ------     -------
  Warning  BackOff    Back-off restarting failed container worker in pod ...
```

Notice how in 5 seconds of reading `Last State`, `Exit Code`, `Limits`, and `Events`, the mystery completely disappears!

---

### Mission 2: Diagnose & Repair All 4 Broken Pods

Let's inspect all four patients in `ckad-m05` right now:

```bash
kubectl -n ckad-m05 get pods
```

You should see **`broken-image`**, **`broken-crash`**, **`broken-config`**, and **`broken-oom`**, each in a different error state. Your goal for `verify.sh`: **all 4 Pods must be `1/1 Running` under their exact original names.** Let's triage and heal them one by one!

#### Patient 1: `broken-image`

1. **Diagnose:** Read the bottom of `describe pod`:
   ```bash
   kubectl -n ckad-m05 describe pod broken-image | tail -n 15
   ```
   **Clue to spot:** `Failed to pull image "taskpulse-api:1.0-typo"` — somebody made a typo in the tag!
2. **Fix:** Because container **`image`** is one of the very few mutable fields on a standalone Pod, you can fix it in-place with a single command (container name is `api`):
   ```bash
   kubectl -n ckad-m05 set image pod/broken-image api=taskpulse-api:1.0
   ```
3. **Verify:** Wait ~3 seconds and check `kubectl -n ckad-m05 get pod broken-image` → **`1/1 Running`**.

#### Patient 2: `broken-crash`

1. **Diagnose:** Since `STATUS` is `CrashLoopBackOff` / `Error`, check the logs of the crashed container with `--previous` (`-p`):
   ```bash
   kubectl -n ckad-m05 logs broken-crash --previous
   ```
   **Clue to spot:** `python3: can't open file '/app/missing.py': [Errno 2] No such file or directory`. Somebody overrode the container's `command:` with a nonexistent script!
2. **Fix:** Because `command:` is **immutable** on a standalone Pod, use **Export → Edit → Force-Replace**:
   ```bash
   kubectl -n ckad-m05 get pod broken-crash -o yaml > fix-crash.yaml
   ```
   Open `fix-crash.yaml` (`nano fix-crash.yaml`), locate these three lines under `spec.containers[0]`:
   ```yaml
     command:
     - python3
     - /app/missing.py
   ```
   **Delete those three lines completely** (so the container falls back to the image's default `CMD`, which runs `/app/server.py`), save the file, and force-replace the Pod:
   ```bash
   kubectl replace --force -f fix-crash.yaml
   ```
3. **Verify:** Check `kubectl -n ckad-m05 get pod broken-crash` → **`1/1 Running`**.

#### Patient 3: `broken-config`

1. **Diagnose:** Read the `Events:` table at the bottom of `describe pod`:
   ```bash
   kubectl -n ckad-m05 describe pod broken-config | tail -n 15
   ```
   **Clue to spot:** `Error: configmap "missing-cfg" not found`. The Pod expects a `ConfigMap` named `missing-cfg` via `envFrom`.
2. **Fix:** Create the missing `ConfigMap` in namespace `ckad-m05`:
   ```bash
   kubectl -n ckad-m05 create configmap missing-cfg --from-literal=GREETING_MESSAGE="Config restored"
   ```
3. **Verify (Watch your prediction come true!):** Do **NOT** delete `broken-config` — just wait ~5–10 seconds and run:
   ```bash
   kubectl -n ckad-m05 get pod broken-config
   ```
   It heals itself to **`1/1 Running`** automatically!

#### Patient 4: `broken-oom`

1. **Diagnose:** Check `Last State` and `Limits` inside `describe pod`:
   ```bash
   kubectl -n ckad-m05 describe pod broken-oom | grep -A12 "State:"
   ```
   **Clue to spot:** `Reason: OOMKilled` and `Exit Code: 137`! Look at its `command:` in `starter/broken-workloads.yaml` (or exported YAML) — the Python script allocates ~40 MiB of RAM (`b"A" * (40 * 1024 * 1024)`), while its `resources.limits.memory` is capped at only `16Mi`!
2. **Fix:** Because `resources:` is **immutable** on a standalone Pod, use **Export → Edit → Force-Replace**:
   ```bash
   kubectl -n ckad-m05 get pod broken-oom -o yaml > fix-oom.yaml
   ```
   Open `fix-oom.yaml` (`nano fix-oom.yaml`), find the `resources:` block under `containers:` (`name: memhog`), and raise memory limits to **`128Mi`** (and requests to **`64Mi`** so requests never exceed limits):
   ```yaml
     resources:
       limits:
         cpu: 100m
         memory: 128Mi       # <-- Raised from 16Mi so 40 MiB fits comfortably!
       requests:
         cpu: 25m
         memory: 64Mi        # <-- Raised from 16Mi
   ```
   Save the file and force-replace the Pod:
   ```bash
   kubectl replace --force -f fix-oom.yaml
   ```
3. **Verify:** Check `kubectl -n ckad-m05 get pod broken-oom` → **`1/1 Running`**.

#### Your Turn (Small Tweak)

Check the stdout logs of `broken-oom` now that it has enough memory:

```bash
kubectl -n ckad-m05 logs broken-oom
```

You should see `Allocated 40 MiB successfully; staying alive.`!

#### Watch What's Happening Under the Hood

```bash
kubectl -n ckad-m05 get pods
kubectl -n ckad-m05 get events --sort-by='.lastTimestamp' | tail -n 15
```

All 6 Pods (`2` from `taskpulse-probed` + all `4` repaired Pods) should now read **`1/1 Running`**!

> **Wait — why did `broken-config` heal itself without a recreate?**
> `kubelet` continuously retries creating the container while stuck in `CreateContainerConfigError`. The moment `missing-cfg` appeared in `etcd`, `kubelet` resolved `envFrom` and launched the container automatically within seconds!

---

## Part 3: Live Vital Signs — `kubectl top` & Filtered Logs *(~20 min)*

> [!NOTE]
> **Vocabulary Box — New Terms in Part 3**
> - **Metrics Server** — A lightweight cluster add-on (`metrics.k8s.io`) that collects live CPU and memory snapshots from every node's `kubelet`/`cAdvisor` (the container resource monitor built into `kubelet`) every ~15–60 seconds.
> - **`kubectl top`** — The command that reads Metrics Server data to display real-time CPU and RAM usage for nodes (`kubectl top nodes`) or Pods (`kubectl top pods`).
> - **millicores (`m`) & Mebibytes (`Mi`)** — Kubernetes' resource units: `1000m` = `1` full CPU core (so `50m` is 5% of one core), and `Mi` = binary megabytes (`1 Mi = 1,048,576 bytes`, very close to MB).
> - **`--sort-by`** — A `kubectl` flag that sorts output by a chosen metric or field (such as `--sort-by=memory` or `--sort-by=cpu`) so the heaviest workload jumps straight to the top.
>
> *Need a refresher on earlier terms? Check the [Plain-English Glossary](../../docs/glossary.md).*

### How Metrics Server & Container Logs Work Under the Hood

When you run `kubectl top pods`, where do those live numbers actually come from?

```text
Linux Kernel cgroups (exact CPU ticks & RAM pages per container)
         │
         ▼  read by
cAdvisor (container monitor built inside every worker node's kubelet)
         │
         ▼  scraped every ~15–60s via kubelet Summary API
Metrics Server (cluster add-on registered at API group metrics.k8s.io)
         │
         ▼  queried by
kubectl top pods / kubectl top nodes
```

Two practical details to remember from this architecture:
1. **Metrics Server is a *point-in-time* monitor, not a historical database.** It keeps only the latest CPU (`m` = millicores, where `1000m = 1` vCPU core) and RAM (`Mi` = Mebibytes) snapshot in memory — primarily to power `kubectl top` and Horizontal Pod Autoscalers (HPA).
2. **Newly started Pods take ~15–30 seconds to appear** while Metrics Server completes its next scrape cycle. If a brand-new Pod doesn't show up yet, wait 15 seconds and re-run!

Meanwhile, **`kubectl logs`** connects through `kube-apiserver` to the node's `kubelet`, which streams the container's standard output (`stdout`) and standard error (`stderr`) log files written by the container runtime under `/var/log/pods/`. High-value flags you'll use constantly:
- `-l app=taskpulse-probed` — stream logs from **every** Pod matching a label selector at once
- `-c <container>` — pick one container inside a multi-container Pod
- `-p` / `--previous` — read the logs of the *previous* crashed container instance
- `--tail=50` / `--since=5m` — trim noisy output down to recent lines

---

### Worked Example (Read This First!): Annotated `top` & `logs` Pipelines

```bash
# View live Pod resource usage sorted by heaviest RAM consumer first
kubectl top pods -n default --sort-by=memory

# Break down usage per container inside multi-container Pods
kubectl top pods -n default --containers

# Save a live metrics snapshot to a text file using standard Linux redirection (>)
kubectl top pods -n default > /tmp/demo-top.txt

# Grab logs from ALL Pods with label app=demo-api, filter with grep, and save to a file
kubectl -n default logs -l app=demo-api | grep "Server started" > /tmp/demo-logs.txt
```

---

### Mission 3: Save Live Metrics & Startup Logs

Here is what `verify.sh` checks for Mission 3:
- **`/tmp/m05-top.txt`** exists and contains valid `kubectl top pods -n ckad-m05` output (showing `Mi`/`Ki` units and your `ckad-m05` Pods)
- **`/tmp/m05-logs.txt`** exists and contains the **`Starting TaskPulse API`** line(s) from your `taskpulse-probed` Pods

Follow these steps in order:

#### Step 1 — Capture Live Pod Metrics into `/tmp/m05-top.txt`

First run `kubectl top pods -n ckad-m05` on screen to verify Metrics Server has scraped your freshly repaired Pods (if it says `metrics not available yet`, wait ~15 seconds and retry):

```bash
kubectl top pods -n ckad-m05
```

Once you see CPU (`m`) and MEMORY (`Mi`) values for your Pods, save the output to `/tmp/m05-top.txt` and verify the file isn't empty:

```bash
kubectl top pods -n ckad-m05 > /tmp/m05-top.txt
cat /tmp/m05-top.txt
```

#### Step 2 — Filter `taskpulse-probed` Startup Logs into `/tmp/m05-logs.txt`

Query logs across all Pods labeled `app=taskpulse-probed`, filter with `grep`, and save to `/tmp/m05-logs.txt`:

```bash
kubectl -n ckad-m05 logs -l app=taskpulse-probed | grep "Starting TaskPulse API" > /tmp/m05-logs.txt
cat /tmp/m05-logs.txt
```

**Healthy checkpoint:** `cat /tmp/m05-logs.txt` prints lines containing `Starting TaskPulse API` (one for each `taskpulse-probed` Pod!).

#### Your Turn (Small Tweak) — Watch What's Happening Under the Hood

Run `kubectl top pods -n ckad-m05 --sort-by=memory` and `kubectl top nodes`. Notice how **`broken-oom`** sits right at the top around ~45–55Mi after allocating its 40 MiB payload! Now you can literally see *why* its old `16Mi` cap triggered Linux's OOM killer.

---

## Part 4: API Deprecations — Speaking Current Kubernetes *(~20 min)*

> [!NOTE]
> **Vocabulary Box — New Terms in Part 4**
> - **`apiVersion` (Group/Version)** — The header at the top of every Kubernetes YAML file (like `batch/v1` or `apps/v1`) telling the API server which API group and schema version to use.
> - **Alpha (`v1alpha1`) / Beta (`v1beta1`) / GA (`v1`)** — The three stability tiers of Kubernetes APIs: **Alpha** is experimental and may change or vanish, **Beta** is well-tested but still evolving, and **GA** (Generally Available, `v1`) is stable for production.
> - **API Deprecation vs. Removal** — **Deprecated** means an older API version still works today (with a warning) while you upgrade; **Removed** means a newer Kubernetes release deleted it completely, so old manifests fail immediately.
> - **`kubectl api-resources`** — Prints every object kind your cluster currently supports along with its shorthand name and exact `APIVERSION`.
> - **`--dry-run=server`** — Sends your YAML to the real API server to validate version, schema, and rules *without* actually creating or saving the object.
>
> *Need a refresher on earlier terms? Check the [Plain-English Glossary](../../docs/glossary.md).*

### How Kubernetes API Groups & Versions Evolve

Every Kubernetes YAML file starts with `apiVersion: <group>/<version>` (except the original "core" group like `Pod` and `Service`, which omits the group prefix and just writes `v1`).

As a Kubernetes feature matures, its API progresses through three stages:
1. **Alpha (`v1alpha1`)** — Disabled by default; fields may change or disappear without notice.
2. **Beta (`v1beta1`)** — Enabled by default; mostly stable, but still allowed to refine field names.
3. **GA / Stable (`v1`)** — Permanent production API with strict backwards-compatibility guarantees.

Once a resource graduates to **`v1`**, Kubernetes follows a strict **deprecation-then-removal** schedule: the old `v1beta1` version stays **deprecated** (working with a warning) for several minor releases so teams can migrate, and is then **completely removed**. For example:
- `CronJob`: `batch/v1beta1` was removed in **Kubernetes v1.25** → replaced by **`batch/v1`**.
- `Ingress`: `extensions/v1beta1` & `networking.k8s.io/v1beta1` were removed in **v1.22** → replaced by **`networking.k8s.io/v1`**.
- `Deployment`: `extensions/v1beta1` & `apps/v1beta1` were removed in **v1.16** → replaced by **`apps/v1`**.

When you apply a removed API version, `kube-apiserver` rejects it immediately at the front door with `no matches for kind ...`. Whenever you hit an outdated manifest (see also [`docs/api-deprecations-guide.md`](../../docs/api-deprecations-guide.md)), run this **4-step migration reflex**:

1. **`kubectl api-resources | grep -i <kind>`** — ask the live cluster which `APIVERSION` it supports today.
2. **`kubectl explain <kind>.spec`** — verify whether any spec field names changed between beta and `v1`.
3. **`kubectl apply --dry-run=server -f <file>.yaml`** — send the migrated file to the real API server to verify version routing, OpenAPI schema, and admission rules *without* saving anything to `etcd` yet.
4. **`kubectl apply -f <file>.yaml`** — apply cleanly!

---

### Worked Example (Read This First!): Migrating a Removed `apiVersion`

Suppose you inherit an old manifest with a removed beta header:

```yaml
# ❌ Before (removed beta API — rejected by modern clusters!)
apiVersion: batch/v1beta1       # <-- Removed in Kubernetes v1.25!
kind: CronJob
metadata:
  name: nightly-audit
...

# ✅ After (upgraded to GA v1!)
apiVersion: batch/v1            # <-- Current stable API discovered via `kubectl api-resources`
kind: CronJob
metadata:
  name: nightly-audit
...
```

And the exact 4-step terminal validation workflow:

```bash
kubectl api-resources | grep -i cronjob               # <-- Step 1: prints "batch/v1"
kubectl explain cronjob.spec                          # <-- Step 2: check spec fields
kubectl apply --dry-run=server -f nightly-audit.yaml  # <-- Step 3: server-side validation!
kubectl apply -f nightly-audit.yaml                   # <-- Step 4: create for real!
```

---

### Mission 4: Migrate `starter/legacy-cronjob.yaml`

Here is what `verify.sh` checks for Mission 4:
- CronJob **`legacy-cleanup`** exists in namespace **`ckad-m05`** using **`apiVersion: batch/v1`**

Follow these steps in order:

#### Step 1 — Inspect the Legacy File and Watch the API Server Reject It

Look at `starter/legacy-cronjob.yaml` and deliberately try applying it as-is so you recognize the exact error message immediately on the CKAD exam:

```bash
cat starter/legacy-cronjob.yaml
kubectl apply -f starter/legacy-cronjob.yaml
```

You should see an immediate error: `no matches for kind "CronJob" in version "batch/v1beta1"`.

#### Step 2 — Discover the Current Supported Version

Ask your cluster which `apiVersion` it uses for `CronJob`:

```bash
kubectl api-resources | grep -i cronjob
```

Look at the `APIVERSION` column: **`batch/v1`**.

#### Step 3 — Copy, Update `apiVersion`, and Validate with `--dry-run=server`

Make a working copy (leaving `starter/legacy-cronjob.yaml` untouched) and change line 4 from `batch/v1beta1` to **`batch/v1`**:

```bash
cp starter/legacy-cronjob.yaml legacy-cronjob-v1.yaml
sed -i 's|batch/v1beta1|batch/v1|' legacy-cronjob-v1.yaml
head -n 8 legacy-cronjob-v1.yaml
```

Validate against the real API server **without** creating it yet:

```bash
kubectl apply --dry-run=server -f legacy-cronjob-v1.yaml
```

**Healthy checkpoint:** You should see `cronjob.batch/legacy-cleanup created (server dry run)`.

#### Step 4 — Apply for Real & Inspect

```bash
kubectl apply -f legacy-cronjob-v1.yaml
kubectl -n ckad-m05 get cronjob legacy-cleanup -o jsonpath='{.apiVersion} {.kind} {.metadata.name} {.spec.schedule}{"\n"}'
```

**Healthy checkpoint:** Output reads `batch/v1 CronJob legacy-cleanup */5 * * * *`.

#### Your Turn (Small Tweak)

Practice your exam lookup speed by inspecting a CronJob field you might be asked to tune on the CKAD:

```bash
kubectl explain cronjob.spec.concurrencyPolicy
```

Notice how `kubectl explain` works completely offline against your cluster's live OpenAPI schema — no docs tab required!

---

## Verify & Lock It In *(~10 min)*

Run the automated verifier to check your probes, all 4 repaired Pods, both `/tmp` files, and the migrated CronJob:

```bash
./verify.sh
```

Once every check passes, review [`solution/solution.md`](solution/solution.md) to compare notes.

### Teach It Back (Quick Active Recall)

Test yourself out loud before clicking to reveal — explaining it in your own words is what makes it stick:

<details>
<summary>1. During a traffic spike, your Pod's <code>readinessProbe</code> fails twice, while <code>livenessProbe</code> keeps passing. What does Kubernetes do?</summary>

`kubelet` sets `Ready=False` and removes the Pod's IP from Service `EndpointSlices` so no new traffic hits it — **without restarting the container**. Once `/readyz` returns `200` again, traffic flows right back.
</details>

<details>
<summary>2. A Java app usually boots in 8 seconds, but occasionally takes 90 seconds after a cold cache. Why is a <code>startupProbe</code> better than setting <code>livenessProbe.initialDelaySeconds: 100</code>?</summary>

With `initialDelaySeconds: 100`, even an 8-second boot sits with zero liveness protection for over a minute and a half — and a 105-second boot still gets killed. A `startupProbe` (e.g., `periodSeconds: 2`, `failureThreshold: 60`) hands off immediately at second 8 while still allowing up to 120 seconds when needed.
</details>

<details>
<summary>3. A container restarts repeatedly with Exit Code <code>137</code>. What killed it, and which command proves it?</summary>

Exit Code `137` (`128 + 9`, `SIGKILL`) almost always means **`OOMKilled`** — the container exceeded `resources.limits.memory`. Confirm under `Last State: Terminated -> Reason: OOMKilled` via `kubectl describe pod <name>`.
</details>

<details>
<summary>4. Why is <code>kubectl apply --dry-run=server</code> better than <code>--dry-run=client</code> when testing a migrated legacy manifest?</summary>

`--dry-run=client` only checks local syntax. `--dry-run=server` sends the object through the real API server's version routing, OpenAPI schema validation, and admission controllers without saving anything to `etcd`.
</details>

---

**Next up → [Module 06: Security, RBAC, Quotas, Scheduling & CRDs](../06-security-rbac-and-quotas/README.md):** TaskPulse is now observable and self-healing — next, we lock down who can touch the cluster, strip root privileges from our containers, cap namespace budgets, and teach Kubernetes a brand-new resource type!
