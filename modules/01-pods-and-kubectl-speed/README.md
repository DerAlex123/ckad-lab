# Module 01 — Pods, Namespaces & `kubectl` Exam Speed

*CKAD Focus: Domain 1 (Application Design & Build, 20%) — standalone & one-shot Pods, `command` vs `args`, Namespaces, Labels/Annotations, and fast `kubectl` querying.*
*Need a quick term lookup anytime? Keep the [Plain-English Glossary](../../docs/glossary.md) open in another tab.*

---

## The Problem Today

In Module 00, you packaged **TaskPulse** into three crisp, non-root images and loaded them into our `kind` cluster. Great — now imagine running `docker run` manually on 40 servers, tracking which IP got which container, restarting dead processes at 3 AM, and tagging everything so your monitoring and load balancers can find it. No thanks.

Today we hand those exact images to Kubernetes. And the very first surprise for every Docker user is this: **Kubernetes refuses to run a bare container.** It always wraps your container inside a **Pod**.

### The 10-Second Mental Model

> [!NOTE]
> **Vocabulary Box — First Steps in Kubernetes**
> - **Pod** — The smallest unit Kubernetes can deploy. It wraps one or more tightly coupled containers that share a single IP address, port space (`localhost`), and optional storage folders (Volumes).
> - **Namespace** — A virtual workspace (like a folder) inside a cluster that separates resources by team or lab (e.g., `ckad-m01`) so names don't collide.
> - **`kubectl`** — The official command-line tool you use to talk to a Kubernetes cluster (deploying objects, checking status, and reading logs).
> - **YAML Manifest** — A plain-text blueprint file written in YAML describing the exact state you want Kubernetes to create and maintain.
> - **Declarative vs. Imperative** — *Imperative* runs a direct one-off action (`kubectl run ...`); *Declarative* hands Kubernetes a YAML manifest (`kubectl apply -f ...`) and lets the cluster keep reality matched to that file.
> - **`--dry-run=client -o yaml`** — Tells `kubectl` to generate and print a clean YAML manifest locally without sending it to the cluster — the #1 speed trick on CKAD.

Think of a **Pod** as a **shared apartment** for one or more tightly coupled containers:

- The apartment has **one street address** (one cluster-routable Pod IP, e.g., `10.244.1.7`) and **one shared phone line / port space** (a shared Linux network namespace). Roommates talk to each other over `localhost`, and two roommates **cannot** both claim port `8080`.
- The apartment has a **shared kitchen** (shared Volumes you can mount into multiple containers).
- Each roommate still keeps **their own bedroom** (separate PID and mount namespaces — isolated processes and root filesystems).

```text
  +----------------------------------------------------------+
  |  Pod: taskpulse-api   (1 IP, shared localhost & volumes) |
  |                                                          |
  |   +--------------------+      +-----------------------+  |
  |   | Container: api     |      | (Optional sidecar     |  |
  |   |  - Own rootfs/PIDs |      |  joins here in M03!)  |  |
  |   |  - Listens :8080   |      |  - Talks via :8080    |  |
  |   +--------------------+      +-----------------------+  |
  +----------------------------------------------------------+
```

> **Initialize your workspace first** (this verifies your Module 00 images are loaded and creates a fresh `ckad-m01` namespace):
> ```bash
> cd ~/ckad-lab/modules/01-pods-and-kubectl-speed
> ./setup.sh
> ```
> **Exam Speed Setup:** In the 2-hour CKAD exam, nobody writes Pod YAML from scratch. Set these two shell shortcuts right now (they work on the real exam too!):
> ```bash
> alias k=kubectl
> export do="--dry-run=client -o yaml"
> ```

---

## Part 1: Deploying Your First Pod (Without Typing Boilerplate)

> [!NOTE]
> **Vocabulary Box — Organizing, Scheduling & Inspecting Pods**
> - **Label** — A searchable `key=value` tag (e.g., `app=taskpulse`) attached to an object so Kubernetes controllers, Services, and `kubectl` can group and find it.
> - **Selector** — A filter rule (like `-l app=taskpulse`) that matches objects carrying specific labels.
> - **Annotation** — A non-searchable `key=value` sticky note attached to an object for humans or tools (e.g., `owner=ckad-student`). Selectors cannot filter on annotations.
> - **`imagePullPolicy`** — Controls when `kubelet` downloads an image from a remote registry: `Always` (always pull over the network), `IfNotPresent` (use a locally loaded image if present — required for `kind`!), or `Never` (only use local images).
> - **Control Plane (`etcd` & `kube-scheduler`)** — `etcd` is the cluster's database saving your YAML objects; `kube-scheduler` picks which worker node will run each new Pod.
> - **`kubectl apply -f` / `describe` / `exec -c`** — `apply -f <file>` creates or updates resources from YAML; `describe` shows full details and troubleshooting Events; `exec -c <container>` runs a command inside one specific container in a Pod.

A **Namespace** (`ckad-m01`) is simply a fenced-off workspace inside the cluster so teams and labs don't collide. Inside it, you organize objects with two kinds of tags that learners mix up all the time:

- **Labels (`metadata.labels`)** are indexed tags that *machines* query — Services, Deployments, and `kubectl get pods -l app=taskpulse` use them to find matching Pods.
- **Annotations (`metadata.annotations`)** are sticky notes for *humans and tools* (like `owner: ckad-student`, git commit SHAs, or controller hints). You **cannot** filter with `-l` on an annotation.

Now here is the #1 `kind` + CKAD gotcha to burn into muscle memory:

```yaml
❌ Broken with local kind images (or :latest) --> ErrImagePull
image: taskpulse-api:1.0
# (if imagePullPolicy defaults to Always, kubelet tries Docker Hub!)

✅ Fixed — tells kubelet to use the image we loaded in Module 00
image: taskpulse-api:1.0
imagePullPolicy: IfNotPresent
```

> **Wait — why not just run `kubectl run ...` directly without saving YAML?**
> You *can* for throwaway tests! But `kubectl run` forces the **container name** to match the **Pod name**, and doesn't let you set annotations or `imagePullPolicy` cleanly in one flag. Generating YAML with `$do` (`--dry-run=client -o yaml`), tweaking 3 lines, and running `kubectl apply -f` takes 15 seconds and gives you total control.

### Mission 1: Deploy the `taskpulse-api` Pod

Create a Pod in namespace **`ckad-m01`** (either scaffold with `kubectl run ... $do > api-pod.yaml` or start from `starter/pod-template.yaml`):

- **Namespace:** `ckad-m01`
- **Pod name:** `taskpulse-api`
- **Labels:** `app=taskpulse`, `tier=api`, `env=dev`
- **Annotation:** `owner=ckad-student`
- **Container name:** `api` *(careful! `kubectl run` names it `taskpulse-api` unless you edit it!)*
- **Image:** `taskpulse-api:1.0` with **`imagePullPolicy: IfNotPresent`**
- **Container Port:** `8080`

> **Before You Run It — Predict!**
> Suppose you accidentally forgot to rename the container from `taskpulse-api` to `api` and already ran `kubectl apply -f api-pod.yaml`. Can you just edit the YAML and re-run `kubectl apply -f api-pod.yaml` to rename the container in place? Guess before you try!

<details>
<summary>Stuck? Open a nudge</summary>

- Scaffold 80% of the file in one shot:
  `kubectl -n ckad-m01 run taskpulse-api --image=taskpulse-api:1.0 --port=8080 --labels="app=taskpulse,tier=api,env=dev" --dry-run=client -o yaml > api-pod.yaml`
- Open `api-pod.yaml` and:
  1. Add `annotations:` under `metadata:` with `owner: ckad-student` (check exact spelling with `kubectl explain pod.metadata.annotations`).
  2. Change `spec.containers[0].name` to `api`.
  3. Add `imagePullPolicy: IfNotPresent` under that container.
- Note on the prediction: container `name` is **immutable** on a running Pod — if you ever need to change it, delete the Pod (`kubectl -n ckad-m01 delete pod taskpulse-api --force`) and re-apply!

</details>

#### Watch What's Happening Under the Hood

When you `kubectl apply`, the API server saves your YAML to `etcd`, `kube-scheduler` picks one of your two worker nodes, and that node's `kubelet` starts a hidden `pause` sandbox container (holding the apartment's IP!) followed by your `api` container. Watch the whole play-by-play:

```bash
# Read the scheduling timeline in Events at the bottom
kubectl -n ckad-m01 describe pod taskpulse-api

# See its cluster IP, which worker node it landed on, and all its labels
kubectl -n ckad-m01 get pod taskpulse-api -o wide --show-labels

# Talk to the live HTTP server from inside the container
kubectl -n ckad-m01 exec taskpulse-api -c api -- \
  python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/').read().decode())"

# Inspect stdout logs
kubectl -n ckad-m01 logs taskpulse-api -c api
```

Look at `"hostname"` in that JSON response: it's `"taskpulse-api"` — Kubernetes automatically set the Pod's `uts` hostname to the Pod name!

---

## Part 2: One-Shot Pods, `restartPolicy`, and the `command` vs `args` Trap

> [!NOTE]
> **Vocabulary Box — Pod Lifecycle, Restarts & Startup Overrides**
> - **`restartPolicy`** — Controls what `kubelet` does when a container exits: `Always` (default — always restart forever), `OnFailure` (retry only if exit code ≠ 0), or `Never` (stop once finished — ideal for one-shot tasks).
> - **Pod Phase (`status.phase`)** — The high-level lifecycle state of a Pod: `Pending` (scheduling or pulling images), `Running` (at least one container is alive), `Succeeded` (all containers exited `0`), or `Failed` (at least one exited non-zero).
> - **`CrashLoopBackOff`** — A status meaning a container keeps exiting and restarting repeatedly, so Kubernetes adds a growing wait timer before trying again.
> - **`command` vs. `args`** — Kubernetes's YAML names for Dockerfile `ENTRYPOINT` and `CMD`: `command` replaces the fixed executable (`ENTRYPOINT`), while `args` replaces only the default CLI flags (`CMD`).

Not every container is a forever-running web server. Sometimes you just want to run a quick check script once and let it exit cleanly.

Every Pod walks a tiny lifecycle state machine (`status.phase`):
`Pending` (scheduling/pulling) → `Running` (at least one container alive) → `Succeeded` (all exited `0`) or `Failed`.

Here are the **two classic CKAD traps** waiting for anyone who launches a one-shot Pod:

**Trap 1: Forgetting `restartPolicy: Never`.**
Pods default to `restartPolicy: Always`. If a short script finishes in 1 second with exit code `0` under `Always`, Kubernetes dutifully restarts it again... and again... until it hits `CrashLoopBackOff`! For a one-shot task, set `restartPolicy: Never` (don't restart at all) or `OnFailure` (only retry if exit code ≠ 0).

**Trap 2: Confusing `command` and `args`.**
Remember our `taskpulse-worker:1.0` image from Module 00? It has `ENTRYPOINT ["python3", "/app/worker.py"]` and `CMD ["--mode=process"]`. Kubernetes maps them like this:
- Dockerfile `ENTRYPOINT` ↔ Pod `spec.containers[].command`
- Dockerfile `CMD` ↔ Pod `spec.containers[].args`

```yaml
❌ Broken — replaces ENTRYPOINT, tries to execute a binary literally named "--mode=process"!
command: ["--mode=process", "--sleep=1"]

✅ Fixed — keeps ENTRYPOINT (python3 /app/worker.py) and swaps only the flags!
args: ["--mode=process", "--sleep=1"]
```

### Mission 2: Run the One-Shot `taskpulse-check` Pod

Create a one-shot Pod in namespace **`ckad-m01`** that runs `taskpulse-worker:1.0` once and finishes cleanly in phase `Succeeded`:

- **Namespace:** `ckad-m01`
- **Pod name:** `taskpulse-check`
- **Image:** `taskpulse-worker:1.0` (`imagePullPolicy: IfNotPresent`)
- **Restart Policy:** `Never`
- **Args:** `["--mode=process", "--sleep=1"]` *(override `args`, NOT `command`!)*

> **Before You Run It — Predict!**
> After `taskpulse-check` finishes cleanly, what word will `kubectl -n ckad-m01 get pods` display in the `STATUS` column — `Succeeded` or `Completed`? And what will `-o jsonpath='{.status.phase}'` print? Take a guess!

<details>
<summary>Stuck? Open a nudge</summary>

- Scaffold with:
  `kubectl -n ckad-m01 run taskpulse-check --image=taskpulse-worker:1.0 --restart=Never --dry-run=client -o yaml -- --mode=process --sleep=1 > check-pod.yaml`
- Notice how `--` puts everything after it into `args:` (whereas `--command -- ...` would put it into `command:`).
- Open `check-pod.yaml`, add `imagePullPolicy: IfNotPresent`, confirm `args:` (not `command:`) is set, and apply!

</details>

#### Watch What's Happening Under the Hood

```bash
kubectl -n ckad-m01 get pod taskpulse-check
kubectl -n ckad-m01 logs taskpulse-check
kubectl -n ckad-m01 get pod taskpulse-check -o jsonpath='{.status.phase}{"\n"}'
```

Did your prediction match? `kubectl get pods` shows `Completed` (the container's termination reason), while the Pod API's actual `status.phase` is `Succeeded` — and the logs print `Batch item processed successfully.`

---

## Part 3: Extracting Cluster Data Like an Exam Pro

> [!NOTE]
> **Vocabulary Box — Fast `kubectl` Querying & Formatting Flags**
> - **`--sort-by`** — Orders `kubectl get` rows by any JSON field inside the object (e.g., `--sort-by=.metadata.name` sorts alphabetically by Pod name).
> - **JSONPath (`-o jsonpath='...'`)** — A compact dot-path query (like `{.status.phase}`) for plucking specific values out of a resource's JSON structure.
> - **`-o custom-columns`** — Prints a custom table using `HEADER:<jsonpath>` pairs (e.g., `NAME:.metadata.name,STATUS:.status.phase`).
> - **`--no-headers`** — Omits the top column title row (`NAME  STATUS ...`) from `kubectl get` output — handy when counting lines or piping to scripts.
> - **`kubectl explain`** — Built-in offline documentation that prints exact YAML field names and descriptions for any resource (e.g., `kubectl explain pod.status`).

A classic CKAD question style doesn't ask you to create anything at all — it asks you to query the cluster, sort or slice the output with `--sort-by`, `-o custom-columns`, or `-o jsonpath`, and save the result to a file in `/tmp`.

Remember: you never have to memorize JSON field names! Run `kubectl -n ckad-m01 get pod taskpulse-api -o json | head -n 40` or `kubectl explain pod.status` whenever you want to verify a path like `.metadata.name` or `.status.phase`.

### Mission 3: Export a Sorted Pod Inventory to `/tmp/m01-pods.txt`

Query all Pods in namespace **`ckad-m01`**, **sorted alphabetically by Pod name**, displaying at least `NAME` and `STATUS`, and write the output to **`/tmp/m01-pods.txt`**.

<details>
<summary>Stuck? Open a nudge</summary>

Check `kubectl get --help | grep -E 'sort-by|custom-columns'`. Either of these clean commands works:
- `kubectl -n ckad-m01 get pods --sort-by=.metadata.name > /tmp/m01-pods.txt`
- `kubectl -n ckad-m01 get pods --sort-by=.metadata.name -o custom-columns=NAME:.metadata.name,STATUS:.status.phase > /tmp/m01-pods.txt`

</details>

#### Watch What's Happening Under the Hood

```bash
cat /tmp/m01-pods.txt
```

Confirm both `taskpulse-api` (`Running`) and `taskpulse-check` (`Completed` or `Succeeded`) appear in alphabetical order.

---

## Verify & Lock It In

Run the automated verifier to check your namespace, Pod specs, labels, annotation, live HTTP response, one-shot `Succeeded` phase, and `/tmp/m01-pods.txt`:

```bash
cd ~/ckad-lab/modules/01-pods-and-kubectl-speed
./verify.sh
```

Once everything passes, take a quick look at [solution/solution.md](solution/solution.md) to compare your workflow and YAML.

### Teach It Back (Quick Active Recall)

1. **You want to put two containers inside the same Pod: a web server listening on port `8080` and a tiny health-checker container that also listens on port `8080`. What happens when the Pod starts?**
   <details><summary>Check your explanation</summary>
   The second container crashes with an "address already in use" bind error. All containers inside a Pod share one Linux network namespace (<code>netns</code>) and IP, so port <code>8080</code> can only be bound by one process.
   </details>

2. **A teammate runs a 5-second database migration script inside a standalone Pod and forgets to set `restartPolicy`. Ten minutes later, `kubectl get pods` shows `CrashLoopBackOff` even though the script exited with code `0`. Why?**
   <details><summary>Check your explanation</summary>
   Pods default to <code>restartPolicy: Always</code>. Even on exit code <code>0</code>, kubelet keeps restarting the container forever, quickly hitting exponential backoff (<code>CrashLoopBackOff</code>). One-shot Pods need <code>restartPolicy: Never</code> (or <code>OnFailure</code>).
   </details>

3. **When should you put `owner=platform-team` in a Label vs. an Annotation, and how does `--dry-run=client -o yaml` help you during an exam?**
   <details><summary>Check your explanation</summary>
   Use <strong>Labels</strong> when Kubernetes controllers, Services, or <code>kubectl -l</code> need to select/filter the object; use <strong>Annotations</strong> for non-identifying human/tool metadata like owner info or build notes. <code>--dry-run=client -o yaml</code> scaffolds clean boilerplate locally in milliseconds without server-side noise so you only edit the few custom fields.
   </details>

**Up next →** Right now `taskpulse-api` has hardcoded defaults, no API secret, and forgets every task the moment it restarts. In **Module 02**, we plug in **ConfigMaps**, **Secrets**, and **PersistentVolumes** — without rebuilding the image once.
