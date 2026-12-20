# Module 03 — Multi-Container Pods, DaemonSets, Jobs & CronJobs

*CKAD Focus: Domain 1 (Application Design & Build, 20%) — Init Containers, Sidecar (classic & native), Adapter, Ambassador, DaemonSets, Jobs, and CronJobs.*
*Need a quick term lookup anytime? Keep the [Plain-English Glossary](../../docs/glossary.md) open in another tab.*

---

## The Problem Today

In Module 02, `taskpulse-api` got proper config, secrets, and storage. Now the operations team drops four very real production requests on your desk:

1. Whenever `taskpulse-api` starts up fresh, **seed 2 starter tasks** into `/data` *before* the API opens its doors — and **stream `api.log` to stdout** without modifying a single line of Python.
2. Run a tiny **monitoring agent on every worker node** in the cluster automatically (including any new node added later).
3. Crunch **4 batch items** using our worker image, running **2 at a time**, then stop cleanly.
4. Generate a **recurring report every 5 minutes** without ever letting two reports overlap.

> [!NOTE]
> **Vocabulary Box — What Is a Workload Controller?**
> - **Workload Controller** — A Kubernetes manager object (such as a `DaemonSet`, `Job`, `CronJob`, or `Deployment`) that watches your cluster and automatically creates, replaces, or schedules Pods to match your desired rules.

None of these belong inside a single bare Pod or a hacked-up bash loop inside `server.py`. Kubernetes has purpose-built patterns and workload controllers for every single one.

> **Initialize your workspace** (`ckad-m03` namespace):
> ```bash
> cd ~/ckad-lab/modules/03-multi-container-and-batch
> ./setup.sh
> ```
> Starter YAML files with `# TODO:` markers live in `starter/`, or scaffold Jobs and CronJobs in seconds with `--dry-run=client -o yaml`.

---

## Part 1: Multi-Container Pods (Prep Cooks & Desk Assistants)

> [!NOTE]
> **Vocabulary Box — Multi-Container Patterns & Shared Volumes**
> - **Multi-Container Pod** — A single Pod running two or more helper containers side-by-side so they share `localhost` and storage folders without modifying your main app's code.
> - **`initContainer` (`spec.initContainers`)** — A setup container that runs *before* the main app containers start and must finish cleanly (`exit 0`) in strict order before the next container launches.
> - **Sidecar Container (Classic vs. Native `restartPolicy: Always`)** — A helper running alongside your main app (e.g., streaming logs). A *Classic Sidecar* lives under `spec.containers` (starts in parallel and can stop a Job from ever finishing); a *Native Sidecar* lives under `spec.initContainers` with `restartPolicy: Always` (starts in order before the main app and stops automatically when main containers exit).
> - **Adapter Pattern** — A sidecar that reformats an app's custom logs or metrics into a standard format for monitoring tools like Prometheus.
> - **Ambassador Pattern** — A sidecar acting as a local network proxy (`127.0.0.1`) that handles external routing, TLS, or database connection pooling for the main app.
> - **Shared `emptyDir` Volume** — A temporary, Pod-scoped directory mounted into multiple containers at once so one container can write files (`tasks.json` or `api.log`) and another can immediately read them.
> - **`runAsUser` / `runAsGroup`** — `securityContext` fields that force containers to run as a specific numeric Linux UID and GID, preventing root vs. non-root file permission clashes across different images.

Because containers in the same Pod share the same apartment (`localhost` + shared volumes), they can team up cleanly without bloating your app's code. Here is the 10-second mental model for all four CKAD multi-container patterns:

- **Init Container** = the **prep cook** who shows up *before* the restaurant opens, chops the vegetables (seeds `/data/tasks.json`), cleans up, and leaves (`exit 0`). Only *after* every init container finishes in strict order do the main containers start!
- **Sidecar** = an **assistant sharing your desk** — reads your log file and ships it, or syncs files alongside you.
  - *Classic Sidecar:* a second container under `spec.containers`. Starts in parallel with the main app (no order guarantee) — and in a `Job`, a forever-running classic sidecar blocks the Job from ever finishing!
  - *Kubernetes Native Sidecar* *(actively tested on CKAD!)*: listed under `spec.initContainers` with **`restartPolicy: Always`**. Kubelet starts it *in order* before your main app, keeps it running alongside it, and **automatically shuts it down** once main containers exit!
- **Adapter** = a sidecar acting as a **translator** (reformatting legacy app logs or metrics into a standard format like Prometheus).
- **Ambassador** = a sidecar acting as a **local receptionist/proxy** (your app calls `127.0.0.1:5432` and the ambassador handles routing, TLS, or DB pooling to the outside world).

```text
  +-------------------------------------------------------------------+
  | Pod: taskpulse-stack   (UID 1000 / GID 1000 / fsGroup 1000)       |
  |                                                                   |
  |  Step 1 (Init, runs FIRST & exits 0):                             |
  |    [ seed-data ] ──writes tasks.json──▶ ( emptyDir: data-vol )    |
  |                                                │                  |
  |  Step 2 (Main + Sidecar run together):         ▼ reads/writes     |
  |    [    api    ] ──writes api.log──▶ ( emptyDir: log-vol )        |
  |                                              │                    |
  |                                              ▼ tails to stdout    |
  |                                      [ log-shipper ]              |
  +-------------------------------------------------------------------+
```

**Watch Out for the Cross-Image Permission Trap!**
`taskpulse-api:1.0` runs as non-root **UID `1000`**, while `busybox:1.36` defaults to **UID `0` (`root`)**.

```yaml
❌ Broken — busybox (root) runs `touch api.log` first -> owned by root:root (0644) -> api (UID 1000) gets Permission Denied!
# (no Pod securityContext)

✅ Fixed — all 3 containers run as UID/GID 1000 and share volumes seamlessly
spec:
  securityContext:
    runAsUser: 1000
    runAsGroup: 1000
    fsGroup: 1000
```

### Mission 1: Build the Multi-Container Pod `taskpulse-stack`

Create Pod **`taskpulse-stack`** in namespace **`ckad-m03`** (start from `starter/pod-stack.yaml.starter`):

1. **Pod-level SecurityContext:** `runAsUser: 1000`, `runAsGroup: 1000`, `fsGroup: 1000`.
2. **Two shared `emptyDir` volumes:**
   - `data-vol` → mounted at `/data`
   - `log-vol` → mounted at `/var/log/taskpulse`
3. **Init container `seed-data`:**
   - Image: `taskpulse-worker:1.0` (`imagePullPolicy: IfNotPresent`)
   - Args: `["--mode=seed", "--data-dir=/data"]`
   - Mounts `data-vol` at `/data`
4. **Main container `api`:**
   - Image: `taskpulse-api:1.0` (`imagePullPolicy: IfNotPresent`), containerPort `8080`
   - Env: `LOG_FILE=/var/log/taskpulse/api.log` and `DATA_DIR=/data`
   - Mounts `data-vol` at `/data` AND `log-vol` at `/var/log/taskpulse`
5. **Sidecar container `log-shipper`:**
   - Image: `busybox:1.36` (`imagePullPolicy: IfNotPresent`)
   - Command: `["sh", "-c", "touch /var/log/taskpulse/api.log && tail -f /var/log/taskpulse/api.log"]`
   - Mounts `log-vol` at `/var/log/taskpulse`
   - **Your choice (`verify.sh` accepts BOTH!):** make `log-shipper` a **native sidecar** (under `initContainers` with `restartPolicy: Always`) *or* a **classic sidecar** (under `containers`).

<details>
<summary>Stuck? Open a nudge</summary>

- Check native sidecar syntax with `kubectl explain pod.spec.initContainers.restartPolicy`.
- For a **native sidecar**, put `log-shipper` right after `seed-data` inside `spec.initContainers:` and add `restartPolicy: Always` ONLY on `log-shipper` (never on `seed-data`!).
- Remember: `busybox:1.36` needs `command: ["sh", "-c", "..."]` (not `args` alone) to run a shell command containing `&&`.

</details>

#### Watch What's Happening Under the Hood

Inspect each container's logs individually with `-c`, then hit `GET /tasks` to confirm the prep cook seeded 2 tasks before `api` even booted:

```bash
kubectl -n ckad-m03 describe pod taskpulse-stack
kubectl -n ckad-m03 logs taskpulse-stack -c seed-data
kubectl -n ckad-m03 logs taskpulse-stack -c api

# Hit /tasks (proves seed-data populated /data AND writes a fresh line to api.log)
kubectl -n ckad-m03 exec taskpulse-stack -c api -- \
  python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/tasks').read().decode())"

# Now watch the sidecar stream api's log lines!
kubectl -n ckad-m03 logs taskpulse-stack -c log-shipper
```

You should see `"count": 2` from `/tasks`, and lines containing `[taskpulse-api v1.0]` flowing out of `log-shipper`'s stdout!

---

## Part 2: DaemonSets — One Security Guard Per Floor

> [!NOTE]
> **Vocabulary Box — DaemonSets & Node Placement**
> - **DaemonSet (`ds`)** — A Kubernetes controller (`apps/v1`) that automatically runs exactly **one copy of a Pod on every eligible node** in the cluster — and deploys a copy onto any new node added later.
> - **Control-Plane Taint & Toleration** — A **taint** (like `NoSchedule`) is a "do not place regular workloads here" repel rule on the control-plane node; a **toleration** is a matching pass on a Pod allowing it there. Because standard DaemonSets don't add that pass, they skip the control-plane node by default and run only on worker nodes.
> - **Deployment** — A controller that maintains a chosen count of identical Pod `replicas` (covered in Module 04 — used below as a quick YAML scaffolding trick since `kubectl` has no `create daemonset` command).
> - **`selector.matchLabels` & `spec.template`** — The two core sections of a controller: `matchLabels` tells the controller which Pods it owns, and `template` is the Pod blueprint it stamps out.

A **DaemonSet** (`apps/v1`) is simple and unforgettable: it puts **exactly one copy of a Pod on every eligible node** in your cluster — and if you add a brand-new server tomorrow, the DaemonSet automatically drops a Pod onto it. That's how Calico networking (`kubectl -n kube-system get ds`), log shippers, and node metrics exporters work.

> **Before You Run It — Predict!**
> Run `kubectl get nodes` — our `kind` cluster has **3 nodes** (`ckad-lab-control-plane`, `ckad-lab-worker`, `ckad-lab-worker2`). When you deploy a standard DaemonSet without special tolerations, how many Pods will it launch: **2** or **3**? Make your bet!

> **Exam Speed Trick:** There is no `kubectl create daemonset` command! Instead, run `kubectl create deployment ... --dry-run=client -o yaml > ds.yaml`, swap `kind: Deployment` → `kind: DaemonSet`, delete `replicas:` and `strategy:`, and you're done in 10 seconds.

### Mission 2: Deploy DaemonSet `node-monitor`

Create a DaemonSet in namespace **`ckad-m03`** (start from `starter/daemonset.yaml.starter` or use the Deployment-conversion trick):
- **Name:** `node-monitor`
- **Selector & Pod template labels:** e.g., `app: node-monitor`
- **Container:** `monitor`, image `busybox:1.36` (`imagePullPolicy: IfNotPresent`)
- **Command:** `["sh", "-c", "while true; do echo node-ok; sleep 30; done"]`

<details>
<summary>Stuck? Open a nudge</summary>

`DaemonSet` uses the exact same `apiVersion: apps/v1`, `spec.selector.matchLabels`, and `spec.template` structure as a `Deployment` — just no `replicas` or `strategy` fields.

</details>

#### Watch What's Happening Under the Hood

```bash
kubectl -n ckad-m03 get ds node-monitor
kubectl -n ckad-m03 get pods -l app=node-monitor -o wide
```

Did you guess **2**? Right on! The `control-plane` node carries a `NoSchedule` taint, so the DaemonSet places one Pod on `ckad-lab-worker` and one on `ckad-lab-worker2`.

---

## Part 3: Jobs — Hire a Moving Crew Until 4 Boxes Are Done

> [!NOTE]
> **Vocabulary Box — Batch Jobs & Completion Knobs**
> - **Job (`batch/v1`)** — A Kubernetes controller for finite, run-to-completion work. Unlike a bare Pod, a Job automatically replaces crashed Pods until the required number of successful runs finish (`exit 0`).
> - **`completions`** — The total number of Pods that must finish cleanly (`exit 0`) before the Job is marked `Complete`.
> - **`parallelism`** — The maximum number of Job Pods allowed to run at the same time.
> - **`backoffLimit`** — How many failed Pod attempts Kubernetes allows before giving up and marking the Job failed (default: `6`).
> - **`activeDeadlineSeconds` / `ttlSecondsAfterFinished`** — Optional safety timers: `activeDeadlineSeconds` aborts the Job after a hard wall-clock timeout; `ttlSecondsAfterFinished` auto-deletes the finished Job after a cooldown.
> - **`-w` (`--watch`)** — A `kubectl get` flag that streams live status updates to your terminal as resources change (press `Ctrl+C` to stop).

In Module 01, we ran a one-shot Pod manually. If that Pod's node crashed halfway through, nobody would replace it. A **Job** (`batch/v1`) is a managed controller for finite work: you tell it how many successful exits you need, and it keeps launching Pods until the job is truly done.

The four `job.spec` knobs to remember (all siblings of `template:`, NOT inside `template.spec:`!):
- `completions`: total successful Pods (`exit 0`) needed before the Job is `Complete`.
- `parallelism`: max Pods allowed to run at the same time.
- `backoffLimit`: how many failed attempts before giving up (default `6`).
- `activeDeadlineSeconds` / `ttlSecondsAfterFinished`: hard wall-clock timeout / auto-cleanup timer after completion.

```yaml
❌ Broken — API server rejects a Job whose Pod template uses restartPolicy: Always!
restartPolicy: Always

✅ Fixed — Jobs MUST use Never or OnFailure
restartPolicy: Never
```

### Mission 3: Run Parallel Batch Job `taskpulse-batch`

Create a Job in namespace **`ckad-m03`** (start from `starter/job.yaml.starter` or scaffold with `kubectl create job`):
- **Name:** `taskpulse-batch`
- **Image:** `taskpulse-worker:1.0` (`imagePullPolicy: IfNotPresent`)
- **Args:** `["--mode=process", "--sleep=1"]`
- **Job settings (`spec`):**
  - `completions: 4`
  - `parallelism: 2`
  - `backoffLimit: 3`
- **Pod template `restartPolicy`:** `Never`

<details>
<summary>Stuck? Open a nudge</summary>

Scaffold fast with:
`kubectl -n ckad-m03 create job taskpulse-batch --image=taskpulse-worker:1.0 --dry-run=client -o yaml -- --mode=process --sleep=1 > job.yaml`
Then add `completions: 4`, `parallelism: 2`, `backoffLimit: 3` directly under `spec:` (check with `kubectl explain job.spec`), and add `imagePullPolicy: IfNotPresent` on the container.

</details>

#### Watch What's Happening Under the Hood

```bash
kubectl -n ckad-m03 get job taskpulse-batch -w
kubectl -n ckad-m03 get pods -l job-name=taskpulse-batch
kubectl -n ckad-m03 logs job/taskpulse-batch
```

Watch `COMPLETIONS` tick `0/4` → `2/4` → `4/4` (Press `Ctrl+C` to stop watching) as two worker Pods run in parallel, finish, and immediately hand off to the next two!

---

## Part 4: CronJobs — A Recurring Calendar Alarm for Jobs

> [!NOTE]
> **Vocabulary Box — CronJobs & Scheduling Controls**
> - **CronJob (`cj`, `batch/v1`)** — A Kubernetes controller that automatically creates a fresh `Job` on a repeating time schedule.
> - **Cron Schedule (`* * * * *`)** — A 5-field Linux time expression (`minute  hour  day-of-month  month  day-of-week`). For example, `"*/5 * * * *"` means "every 5 minutes."
> - **`concurrencyPolicy`** — Decides what happens if a scheduled tick arrives while the previous Job is still running: `Allow` (overlap both), `Forbid` (skip the new run), or `Replace` (cancel the old run and start a fresh one).
> - **`successfulJobsHistoryLimit` / `failedJobsHistoryLimit`** — How many completed or failed Jobs Kubernetes keeps around for log inspection before auto-deleting older ones (defaults: `3` and `1`).
> - **`--from=cronjob/<name>`** — A `kubectl create job` flag that immediately triggers a one-off manual Job from a CronJob's `jobTemplate`, so you can verify it right now without waiting for the schedule.

A **CronJob** (`batch/v1`) simply stamps out a fresh `Job` on a classic 5-field cron schedule (`min hour day-of-month month day-of-week`, e.g., `"*/5 * * * *"` = every 5 minutes).

> **Wait — why not just install `cron` inside the `taskpulse-api` container?**
> Because if `taskpulse-api` scales to 3 replicas, your cron job runs 3 times simultaneously and duplicates every report! A Kubernetes `CronJob` runs once on schedule independently of your API replicas, tracks history (`successfulJobsHistoryLimit` / `failedJobsHistoryLimit`), and lets you pick what happens if a previous run is still slow: `concurrencyPolicy: Allow` (overlap), **`Forbid`** (skip the new one), or `Replace` (kill the old one and start fresh).

> **Before You Run It — Predict!**
> You're in the middle of the CKAD exam and just created a CronJob scheduled for every 5 minutes (`*/5 * * * *`). You only have 4 minutes left — do you have to sit there staring at the clock to verify that its container actually works? How can you trigger it *right now*?

### Mission 4: Create CronJob `taskpulse-reporter`

Create a CronJob in namespace **`ckad-m03`** (start from `starter/cronjob.yaml.starter` or scaffold with `kubectl create cronjob`):
- **Name:** `taskpulse-reporter`
- **Schedule:** `"*/5 * * * *"`
- **History & concurrency (`cronjob.spec`):**
  - `successfulJobsHistoryLimit: 2`
  - `failedJobsHistoryLimit: 1`
  - `concurrencyPolicy: Forbid`
- **Job template container:**
  - Image: `taskpulse-worker:1.0` (`imagePullPolicy: IfNotPresent`)
  - Args: `["--mode=report"]`
  - Pod `restartPolicy: OnFailure` (or `Never`)

<details>
<summary>Stuck? Open a nudge</summary>

- Scaffold fast with:
  `kubectl -n ckad-m03 create cronjob taskpulse-reporter --image=taskpulse-worker:1.0 --schedule="*/5 * * * *" --dry-run=client -o yaml -- --mode=report > cronjob.yaml`
- Add `successfulJobsHistoryLimit: 2`, `failedJobsHistoryLimit: 1`, and `concurrencyPolicy: Forbid` directly under `spec:` (siblings of `jobTemplate:`; verify with `kubectl explain cronjob.spec`).
- Don't forget `imagePullPolicy: IfNotPresent` inside the container spec!

</details>

#### Watch What's Happening Under the Hood

Never wait 5 minutes to test a CronJob — spawn an instant manual Job straight from its template!

```bash
kubectl -n ckad-m03 get cronjob taskpulse-reporter
kubectl -n ckad-m03 describe cronjob taskpulse-reporter

# Instant exam test trick — trigger a one-off run right now!
kubectl -n ckad-m03 create job manual-report --from=cronjob/taskpulse-reporter
kubectl -n ckad-m03 logs job/manual-report
```

---

## Verify & Lock It In

Run the automated verifier (it verifies `seed-data`, `api`, `log-shipper` — classic OR native! — seeded tasks, shipped logs, DaemonSet across workers, 4/4 Job completions, and all CronJob settings):

```bash
cd ~/ckad-lab/modules/03-multi-container-and-batch
./verify.sh
```

Once every check passes, compare classic vs. native sidecar YAML in [solution/solution.md](solution/solution.md).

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
