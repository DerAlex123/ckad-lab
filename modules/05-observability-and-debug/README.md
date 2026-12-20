# Module 05 — Observability, Health Probes, Debugging & API Deprecations

> Namespace: `ckad-m05` · Time: ~3h · CKAD: Application Observability and Maintenance (15%) · Reference: [Plain-English Glossary](../../docs/glossary.md)

## The Problem Today

In **Module 04**, you rolled out TaskPulse v2.0 with zero-downtime strategies — *or so it looked*. Right now, Kubernetes only checks whether the container's main process (`PID 1`) exists. If TaskPulse takes 3 seconds to warm up its cache, Kubernetes sends traffic too early; if a deadlock freezes the server while `PID 1` stays alive, Kubernetes happily keeps routing users into a black hole!

To make matters worse, your pager just went off: four broken Pods are failing in `ckad-m05`, leadership wants live CPU/memory snapshots plus startup logs, and a legacy `CronJob` manifest from an older cluster refuses to apply. Today you put on your on-call doctor coat.

### Spin Up Your Lab First

Seed `ckad-m05` with the four broken Pods, wait ~5–10 seconds for their symptoms to show up, and take a first look:

```bash
cd ~/ckad-lab/modules/05-observability-and-debug
./setup.sh
sleep 8
kubectl -n ckad-m05 get pods
```

Leave those four patients in the waiting room for a few minutes — first, let's teach Kubernetes how to actually check TaskPulse's pulse.

---

## Part 1: The Three Health Probes — Oven, Open Sign & Pulse Check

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

Just because a process is running doesn't mean it's ready for customers or hasn't frozen solid. **Kubelet** runs up to three independent probes inside the node, each answering a different question:

1. **`startupProbe`** — *"Is the oven warmed up yet?"* Runs first on slow-starting apps and **pauses both readiness and liveness probes** until it succeeds **once**. If it burns through `failureThreshold`, kubelet kills and restarts the container.
2. **`readinessProbe`** — *"Are you taking orders right now?"* Runs continuously after startup. If it fails, kubelet marks the Pod `Ready=False` and pulls its IP out of Service EndpointSlices — **without restarting the container**. Once it passes again, traffic resumes.
3. **`livenessProbe`** — *"Are you frozen and need a reboot?"* Runs continuously after startup. If it fails `failureThreshold` times in a row, kubelet **kills and restarts** the container (`RESTARTS +1`).

```mermaid
flowchart LR
    START["Container Starts"] --> SP{"startupProbe<br/>(blocks others until<br/>1st success)"}
    SP -- "fails > threshold" --> K1["Kubelet kills &<br/>restarts container"]
    SP -- "succeeds once" --> ACT["Active Monitoring"]
    ACT --> RP{"readinessProbe<br/>(continuous)"}
    ACT --> LP{"livenessProbe<br/>(continuous)"}
    RP -- "fails" --> OFF["Ready=False<br/>Pulled from Service<br/>(NO restart!)"]
    RP -- "recovers" --> ON["Ready=True<br/>Back in Service"]
    LP -- "fails > threshold" --> K2["Kubelet kills &<br/>restarts container<br/>(RESTARTS +1)"]
```

Each probe checks health via **`httpGet`** (HTTP `200–399` = healthy), **`tcpSocket`** (port accepts a connection), or **`exec`** (command exits `0`), tuned with `periodSeconds` (how often), `failureThreshold` (strikes before action), `timeoutSeconds`, and `initialDelaySeconds`.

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

### Mission 1: Configure All Three Probes on `taskpulse-probed`

In namespace **`ckad-m05`**, create Deployment **`taskpulse-probed`** (peek at `starter/taskpulse-probed-todo.yaml` or run `kubectl explain` instead of hand-guessing YAML):
- **`2`** replicas
- Image: **`taskpulse-api:1.0`** (`imagePullPolicy: IfNotPresent`), container port **`8080`**
- Environment variable: **`STARTUP_DELAY_SEC: "3"`** *(simulates a 3-second warm-up where `/readyz` returns HTTP `503`!)*
- All three probes targeting port **`8080`**:
  - **`startupProbe`**: HTTP `GET` **`/readyz`** (e.g., `periodSeconds: 2`, `failureThreshold: 15`)
  - **`readinessProbe`**: HTTP `GET` **`/readyz`** (e.g., `periodSeconds: 3`, `failureThreshold: 2`)
  - **`livenessProbe`**: HTTP `GET` **`/healthz`** (e.g., `periodSeconds: 5`, `failureThreshold: 3`)

<details>
<summary>Stuck? Open a nudge — Checking exact probe syntax</summary>

```bash
kubectl explain deployment.spec.template.spec.containers.startupProbe.httpGet
kubectl explain deployment.spec.template.spec.containers.readinessProbe
kubectl explain deployment.spec.template.spec.containers.livenessProbe
```
Generate the base Deployment with `kubectl -n ckad-m05 create deploy taskpulse-probed --image=taskpulse-api:1.0 --replicas=2 --port=8080 --dry-run=client -o yaml > taskpulse-probed.yaml`, then add `imagePullPolicy: IfNotPresent`, `env`, and the three probes.
</details>

#### Watch What's Happening Under the Hood (Live Chaos Test!)

First verify both Pods passed their 3-second startup warm-up and reached `1/1 Ready`, then test your prediction live on one Pod:

```bash
kubectl -n ckad-m05 describe deploy taskpulse-probed | grep -A2 -E "Liveness|Readiness|Startup"
POD=$(kubectl -n ckad-m05 get pod -l app=taskpulse-probed -o jsonpath='{.items[0].metadata.name}')

# 1) Trip readiness -> watch READY drop 1/1 -> 0/1 while RESTARTS stays 0! (Ctrl+C once 0/1)
kubectl -n ckad-m05 exec "$POD" -- python3 -c "import urllib.request; print(urllib.request.urlopen(urllib.request.Request('http://127.0.0.1:8080/admin/unready', method='POST')).read().decode())"
kubectl -n ckad-m05 get pod "$POD" -w

# Restore readiness:
kubectl -n ckad-m05 exec "$POD" -- python3 -c "import urllib.request; print(urllib.request.urlopen(urllib.request.Request('http://127.0.0.1:8080/admin/ready', method='POST')).read().decode())"

# 2) Trip liveness -> watch kubelet kill & restart the container (RESTARTS +1)! (Ctrl+C once back to 1/1)
kubectl -n ckad-m05 exec "$POD" -- python3 -c "import urllib.request; print(urllib.request.urlopen(urllib.request.Request('http://127.0.0.1:8080/admin/fail-health', method='POST')).read().decode())"
kubectl -n ckad-m05 get pod "$POD" -w

# Read the logs from the container that kubelet just killed:
kubectl -n ckad-m05 logs "$POD" --previous
```

> **Wait — why didn't `STARTUP_DELAY_SEC=3` cause a restart when `/readyz` returned `503` on second 1?**
> Because `startupProbe` gave the container a 30-second runway (`15 × 2s`) while holding `readinessProbe` and `livenessProbe` back. The instant `/readyz` flipped to `200` at second 3, `startupProbe` retired and active monitoring began!

---

## Part 2: The Doctor's 3-Step Triage — Rescuing 4 Broken Pods

> [!NOTE]
> **Vocabulary Box — New Terms in Part 2**
> - **`ImagePullBackOff`** *(and `ErrImagePull`)* — Pod status meaning Kubernetes failed to download the container image (wrong tag, typo, or missing credentials) and is pausing longer between each retry.
> - **`CrashLoopBackOff`** — Pod status meaning the container starts, immediately crashes with a non-zero exit code, and Kubernetes keeps restarting it with growing back-off delays (`10s`, `20s`, `40s`…).
> - **`CreateContainerConfigError`** — Pod status meaning Kubernetes couldn't even create the container because a referenced `ConfigMap`, `Secret`, or key does not exist yet.
> - **`OOMKilled` (Exit Code `137`)** — *Out Of Memory Killed*: the container exceeded its `resources.limits.memory` cap, so the Linux kernel immediately killed it with `SIGKILL` (signal `9` → exit code `128 + 9 = 137`).
> - **`kubectl describe` Events** — The timestamped activity log at the bottom of `kubectl describe pod` showing exactly why scheduling, image pulls, configs, or probes failed.
> - **`kubectl logs --previous` (`-p`)** — Prints logs from the *previous* (already crashed) container instance instead of the freshly restarted one whose logs may still be empty.
> - **Immutable Pod Fields** — Settings on a standalone Pod (like `command`, `env`, or `resources`) that Kubernetes won't let you edit in place — export the YAML, edit it, and recreate the Pod with `kubectl replace --force`.

When a Pod breaks on the CKAD exam, **never guess blindly**. Run the **Doctor's 3-Step Triage** in under 60 seconds:

```text
1. Check vitals   ──► kubectl -n <ns> get pods -o wide
                      (spot the STATUS: ImagePullBackOff / CreateContainerConfigError / CrashLoopBackOff / OOMKilled)

2. Read the chart ──► kubectl -n <ns> describe pod <name>
                      (jump straight to State, Last State + Exit Code, and the bottom Events table!)
                      Bonus: kubectl -n <ns> get events --sort-by='.lastTimestamp'

3. Hear the logs  ──► kubectl -n <ns> logs <pod> [-c <container>] --previous
                      (ALWAYS try -p / --previous when RESTARTS > 0 — the current container may have just booted!)
```

Four classic symptoms you'll recognize for life after this lab:
- **`ErrImagePull` / `ImagePullBackOff`** → Bad tag, typo, or missing registry credentials. Root cause sits in `describe` Events.
- **`CreateContainerConfigError`** → Referenced `ConfigMap` or `Secret` (or key) doesn't exist yet. Root cause sits in `describe` Events.
- **`CrashLoopBackOff`** → Container starts and exits non-zero repeatedly. Root cause sits in `logs --previous` + Exit Code.
- **`OOMKilled` (Exit Code `137`)** → Process exceeded `resources.limits.memory`, so the Linux kernel fired `SIGKILL` (`128 + 9 = 137`). Confirm under `Last State` in `describe`.

> **Exam Trap — Editing Immutable Pod Fields:**
> Unlike a Deployment, a standalone `Pod` won't let you `kubectl edit` fields like `command` or `resources` in place.
> ```bash
> # ❌ Broken: kubectl edit pod broken-oom  -->  "pod updates may not change fields other than image..."
>
> # ✅ Fixed: Export, edit the file, and force-replace the Pod!
> kubectl -n ckad-m05 get pod broken-oom -o yaml > fix-oom.yaml
> # edit fix-oom.yaml ...
> kubectl replace --force -f fix-oom.yaml
> ```

> **Before You Run It — Predict!**
> One of your four patients, **`broken-config`**, is stuck in `CreateContainerConfigError` because its `ConfigMap` doesn't exist yet.
> **Once you create that missing ConfigMap, do you need to delete and recreate `broken-config`, or will kubelet start it automatically?**
> Make your call, then watch it happen in Mission 2!

### Mission 2: Diagnose & Repair All 4 Broken Pods

In namespace **`ckad-m05`**, diagnose and fix all four Pods seeded by `setup.sh` so **every single one is `1/1 Running` under its exact original name** (do not delete them without recreating them with the same name!):
1. **`broken-image`**
2. **`broken-crash`**
3. **`broken-config`**
4. **`broken-oom`**

<details>
<summary>Stuck? Open a nudge — Triage commands for each patient</summary>

```bash
kubectl -n ckad-m05 describe pod broken-image  | tail -n 15
kubectl -n ckad-m05 logs broken-crash --previous
kubectl -n ckad-m05 describe pod broken-config | tail -n 15
kubectl -n ckad-m05 describe pod broken-oom    | grep -A10 "Last State"
```
</details>

<details>
<summary>Stuck? Open a nudge — Clean fix for each Pod</summary>

- **`broken-image`**: Fix the tag typo in-place (image *is* one of the few editable Pod fields!):
  `kubectl -n ckad-m05 set image pod/broken-image api=taskpulse-api:1.0`
- **`broken-crash`**: Export YAML (`kubectl -n ckad-m05 get pod broken-crash -o yaml > fix-crash.yaml`), delete the bad `command:` override so it uses the image's default `server.py`, and run `kubectl replace --force -f fix-crash.yaml`.
- **`broken-config`**: Create the missing ConfigMap `missing-cfg`:
  `kubectl -n ckad-m05 create cm missing-cfg --from-literal=GREETING_MESSAGE="Config restored"`
- **`broken-oom`**: Export YAML, raise `resources.limits.memory` to **`128Mi`** (128 mebibytes, and `requests.memory` to e.g. `64Mi` so the 40 MiB allocation fits comfortably), and run `kubectl replace --force -f fix-oom.yaml`.
</details>

#### Watch What's Happening Under the Hood

```bash
kubectl -n ckad-m05 get pods
kubectl -n ckad-m05 get events --sort-by='.lastTimestamp' | tail -n 15
```

> **Wait — why did `broken-config` heal itself without a recreate?**
> Kubelet continuously retries creating the container when stuck in `CreateContainerConfigError`. The moment `missing-cfg` appeared in etcd, kubelet resolved `envFrom` and launched the container automatically within seconds!

---

## Part 3: Live Vital Signs — `kubectl top` & Filtered Logs

> [!NOTE]
> **Vocabulary Box — New Terms in Part 3**
> - **Metrics Server** — A lightweight cluster add-on (`metrics.k8s.io`) that collects live CPU and memory snapshots from every node's `kubelet`/`cAdvisor` (the container resource monitor built into kubelet) every ~15–60 seconds.
> - **`kubectl top`** — The command that reads Metrics Server data to display real-time CPU and RAM usage for nodes (`kubectl top nodes`) or Pods (`kubectl top pods`).
> - **millicores (`m`) & Mebibytes (`Mi`)** — Kubernetes' resource units: `1000m` = `1` full CPU core (so `50m` is 5% of one core), and `Mi` = binary megabytes (`1 Mi = 1,048,576 bytes`, very close to MB).
> - **`--sort-by`** — A `kubectl` flag that sorts output by a chosen metric or field (such as `--sort-by=memory` or `--sort-by=cpu`) so the heaviest workload jumps straight to the top.

Once workloads are healthy, you need fast snapshots of resource usage and log trails:
- **`kubectl top`** talks to **Metrics Server** (`metrics.k8s.io`), which scrapes live CPU (millicores `m`) and memory (`Mi`) from each node's kubelet/cAdvisor every ~15–60 seconds. *(Tip: brand-new Pods take ~15–30 seconds to show up — don't panic if a freshly fixed Pod isn't listed immediately!)*
- **`kubectl logs`** streams standard output/error (`stdout`/`stderr`) straight from the runtime; combine `-l app=...` (all Pods in a Deployment), `-c <container>`, `-p` (previous crashed instance), `--since=5m`, and `--tail=50` to cut through noise fast.

### Mission 3: Save Live Metrics & Startup Logs

1. Wait ~15–30s if any Pod just started, then save the full output of **`kubectl top pods -n ckad-m05`** to **`/tmp/m05-top.txt`**.
2. Filter the logs of your **`taskpulse-probed`** Pods and save the line(s) containing **`Starting TaskPulse API`** to **`/tmp/m05-logs.txt`**.

<details>
<summary>Stuck? Open a nudge — Redirecting top and filtered logs</summary>

```bash
kubectl top pods -n ckad-m05 > /tmp/m05-top.txt
cat /tmp/m05-top.txt

kubectl -n ckad-m05 logs -l app=taskpulse-probed | grep "Starting TaskPulse API" > /tmp/m05-logs.txt
cat /tmp/m05-logs.txt
```
</details>

#### Watch What's Happening Under the Hood

Run `kubectl top pods -n ckad-m05 --sort-by=memory` — notice how `broken-oom` sits right near ~45–55Mi after allocating its 40 MiB payload! Now you can literally see *why* its old `16Mi` cap got it killed.

---

## Part 4: API Deprecations — Speaking Current Kubernetes

> [!NOTE]
> **Vocabulary Box — New Terms in Part 4**
> - **`apiVersion` (Group/Version)** — The header at the top of every Kubernetes YAML file (like `batch/v1` or `apps/v1`) telling the API server which API group and schema version to use.
> - **Alpha (`v1alpha1`) / Beta (`v1beta1`) / GA (`v1`)** — The three stability tiers of Kubernetes APIs: **Alpha** is experimental and may change or vanish, **Beta** is well-tested but still evolving, and **GA** (Generally Available, `v1`) is stable for production.
> - **API Deprecation vs. Removal** — **Deprecated** means an older API version still works today (with a warning) while you upgrade; **Removed** means a newer Kubernetes release deleted it completely, so old manifests fail immediately.
> - **`kubectl api-resources`** — Prints every object kind your cluster currently supports along with its shorthand name and exact `APIVERSION`.
> - **`--dry-run=server`** — Sends your YAML to the real API server to validate version, schema, and rules *without* actually creating or saving the object.

Kubernetes retires old beta API versions (`batch/v1beta1` CronJobs, `extensions/v1beta1` Ingresses) a few minor releases after stable `v1` arrives. Applying an old manifest fails immediately at the API server's front door with `no matches for kind ...`.

Whenever you hit a deprecated manifest on the CKAD exam (see also [`docs/api-deprecations-guide.md`](../../docs/api-deprecations-guide.md)), run this 4-step reflex:
1. **`kubectl api-resources | grep -i <kind>`** — check the cluster's supported API group/version.
2. **`kubectl explain <kind>.spec`** — verify field names haven't shifted.
3. **`kubectl apply --dry-run=server -f <file>.yaml`** — validate against the live API server without creating anything yet.
4. **`kubectl apply -f <file>.yaml`** — apply cleanly.

### Mission 4: Migrate `starter/legacy-cronjob.yaml`

Inspect **`starter/legacy-cronjob.yaml`** — it defines CronJob **`legacy-cleanup`** in namespace `ckad-m05` using the removed `batch/v1beta1` API.

1. Try applying `starter/legacy-cronjob.yaml` as-is and read the exact error from the API server.
2. Confirm the current stable `CronJob` API version with `kubectl api-resources`.
3. Create a migrated copy using **`apiVersion: batch/v1`**, validate it with `--dry-run=server`, and apply it so CronJob **`legacy-cleanup`** exists in **`ckad-m05`**.

<details>
<summary>Stuck? Open a nudge — 4-step migration commands</summary>

```bash
kubectl api-resources | grep -i cronjob
kubectl explain cronjob.spec
cp starter/legacy-cronjob.yaml legacy-cronjob-v1.yaml
# Edit legacy-cronjob-v1.yaml: change batch/v1beta1 -> batch/v1
kubectl apply --dry-run=server -f legacy-cronjob-v1.yaml
kubectl apply -f legacy-cronjob-v1.yaml
```
</details>

#### Watch What's Happening Under the Hood

```bash
kubectl -n ckad-m05 get cronjob legacy-cleanup -o jsonpath='{.apiVersion} {.kind} {.metadata.name} {.spec.schedule}{"\n"}'
```

You should see `batch/v1 CronJob legacy-cleanup ...`.

---

## Verify & Lock It In

Run the automated verifier to check your probes, all 4 repaired Pods, both `/tmp` files, and the migrated CronJob:

```bash
./verify.sh
```

Once every check passes, review [`solution/solution.md`](solution/solution.md) to compare notes.

### Teach It Back (Quick Active Recall)

<details>
<summary>1. During a traffic spike, your Pod's <code>readinessProbe</code> fails twice, while <code>livenessProbe</code> keeps passing. What does Kubernetes do?</summary>

Kubelet sets `Ready=False` and removes the Pod's IP from Service EndpointSlices so no new traffic hits it — **without restarting the container**. Once `/readyz` returns `200` again, traffic flows right back.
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

`--dry-run=client` only checks local syntax. `--dry-run=server` sends the object through the real API server's version routing, OpenAPI schema validation, and admission controllers without saving anything to etcd.
</details>

---

**Next up → [Module 06: Security, RBAC, Quotas, Scheduling & CRDs](../06-security-rbac-and-quotas/README.md):** TaskPulse is now observable and self-healing — next, we lock down who can touch the cluster, strip root privileges from our containers, cap namespace budgets, and teach Kubernetes a brand-new resource type!
