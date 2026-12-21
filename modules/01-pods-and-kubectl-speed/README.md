# Module 01 — Pods, Namespaces & `kubectl` Exam Speed

> ⏱ **Estimated Duration:** ~1h 30m *(reading + hands-on lab + verification)*

*CKAD Focus: Domain 1 (Application Design & Build, 20%) — standalone & one-shot Pods, `command` vs `args`, Namespaces, Labels/Annotations, and fast `kubectl` querying.*
*Need a quick term lookup anytime? Keep the [Plain-English Glossary](../../docs/glossary.md) open in another tab.*

> [!TIP]
> **First time touching Kubernetes or YAML?** Welcome! Just like Module 00, this guide explains how Kubernetes works under the hood, teaches you how to read and write Kubernetes YAML from scratch, shows a fully annotated example before every exercise, and guides you step by step through every file and command.

---

## The Problem Today *(~10 min)*

In Module 00, you packaged **TaskPulse** into three clean, non-root Docker images and loaded them into our local `kind` cluster. Great — now imagine running `docker run` manually on 40 Linux servers, tracking which server has free RAM, assigning IP addresses, restarting crashed containers at 3 AM, and tagging everything so load balancers can find them. Nobody wants to do that by hand.

That is the exact problem **Kubernetes** solves. You hand Kubernetes a plain-text description of *what you want running*, and Kubernetes continuously works behind the scenes to make reality match your request.

### How a Kubernetes Cluster Works (From First Principles)

> [!NOTE]
> **Vocabulary Box — First Steps in Kubernetes**
> - **Cluster (Control Plane + Worker Nodes)** — A group of Linux machines acting as one computer. The **Control Plane** makes decisions (API server, `etcd` database, `kube-scheduler`); **Worker Nodes** actually run your containers (via `kubelet` + `containerd`).
> - **Pod** — The smallest unit Kubernetes can schedule and run. It wraps one or more tightly coupled containers that share a single IP address, port space (`localhost`), and optional storage folders (Volumes).
> - **Namespace** — A virtual workspace (like a folder) inside a cluster that separates resources by team or lab (e.g., `ckad-m01`) so object names don't collide.
> - **`kubectl`** — The command-line client you use to talk to the Kubernetes API server (creating objects, checking status, reading logs, and exec'ing into containers).
> - **YAML Manifest** — A plain-text blueprint file written in YAML describing the exact Kubernetes object you want the cluster to create and maintain.
> - **Declarative vs. Imperative** — *Imperative* runs a direct one-off command (`kubectl run ...`); *Declarative* hands Kubernetes a YAML file (`kubectl apply -f ...`) describing the desired end state.
> - **`--dry-run=client -o yaml`** — Tells `kubectl` to generate and print a valid YAML manifest locally without sending it to the cluster — the #1 speed trick on the CKAD exam.

Before running a single command, picture the two halves of our `kind` cluster (you can verify them right now by running `kubectl get nodes`):

```text
  Your terminal (kubectl)
         │  HTTPS REST API call
         ▼
  +-------------------------------------------------------------+
  |  CONTROL PLANE NODE  (ckad-lab-control-plane)               |
  |   1. kube-apiserver  --> validates your YAML & accepts API  |
  |   2. etcd            --> database storing every cluster obj |
  |   3. kube-scheduler  --> picks a worker node for new Pods   |
  +------------------------------+------------------------------+
                                 │
              ┌──────────────────┴──────────────────┐
              ▼                                     ▼
  +------------------------+            +------------------------+
  |  WORKER NODE 1         |            |  WORKER NODE 2         |
  |  (ckad-lab-worker)     |            |  (ckad-lab-worker2)    |
  |   • kubelet (agent)    |            |   • kubelet (agent)    |
  |   • containerd runtime |            |   • containerd runtime |
  |   • Runs your Pods!    |            |   • Runs your Pods!    |
  +------------------------+            +------------------------+
```

And here is the very first surprise for every Docker user: **Kubernetes refuses to run a bare container.** It always wraps your container inside a **Pod**.

Think of a **Pod** as a **shared apartment** for one or more tightly coupled containers:
- The apartment has **one street address** (one cluster-routable Pod IP, e.g. `10.244.1.7`) and **one shared port space** (a shared Linux `net` namespace). Inside the Pod, containers talk to each other over `localhost` (`127.0.0.1`), and two containers in the same Pod **cannot** both listen on port `8080`.
- The apartment has a **shared kitchen** (optional Volumes mounted into multiple containers).
- Each container keeps **its own bedroom** (separate `pid` and `mnt` namespaces — its own isolated filesystem and process tree).
- Behind the scenes, `kubelet` starts a tiny hidden `pause` container whose only job is to hold the apartment's network namespace open while your containers run.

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

### Initialize Your Module 01 Workspace

Run `./setup.sh` first — it confirms your Module 00 images are loaded in `kind` and creates a fresh **`ckad-m01`** namespace:

```bash
cd ~/ckad-lab/modules/01-pods-and-kubectl-speed
./setup.sh
```

Let's also check what nodes and namespaces currently exist in your cluster:

```bash
kubectl get nodes
kubectl get namespaces
```

You should see 3 nodes (`ckad-lab-control-plane`, `ckad-lab-worker`, `ckad-lab-worker2`, all `Ready`) and your newly created `ckad-m01` namespace.

> **Exam Speed Setup (Optional, Recommended):** In the 2-hour CKAD exam, nobody writes Pod YAML from scratch. Set these two shell shortcuts right now (they work in this terminal and on the real exam!):
> ```bash
> alias k=kubectl
> export do="--dry-run=client -o yaml"
> ```
> *(In the step-by-step instructions below, we'll still write out full `kubectl` commands so everything works even if you open a fresh terminal without the aliases.)*

---

## Part 1: Reading & Writing Kubernetes YAML + Deploying Your First Pod *(~35 min)*

> [!NOTE]
> **Vocabulary Box — Organizing, Scheduling & Inspecting Pods**
> - **Label (`metadata.labels`)** — A searchable `key: value` tag (e.g., `app: taskpulse`) attached to an object so Kubernetes controllers, Services, and `kubectl -l` can find and group matching objects.
> - **Selector** — A filter rule (like `-l app=taskpulse`) that matches objects carrying specific labels.
> - **Annotation (`metadata.annotations`)** — A non-searchable `key: value` sticky note attached to an object for humans or tools (e.g., `owner: ckad-student`). Selectors cannot filter on annotations.
> - **`imagePullPolicy`** — Tells `kubelet` when to download an image from a remote registry: `Always` (always hit the network), `IfNotPresent` (use a locally loaded image if already on the node — **essential for `kind`!**), or `Never` (refuse to pull over the network).
> - **`kubectl apply -f <file>`** — Sends your YAML manifest to the API server to create (or update) the resource.
> - **`kubectl describe pod <name>`** — Prints full live details of a Pod plus its **Events** log at the bottom (your #1 debugging tool!).
> - **`kubectl exec <pod> -c <container> -- <cmd>`** — Runs a command inside one specific container of a running Pod (the Kubernetes equivalent of `docker exec`).
> - **`kubectl logs <pod> -c <container>`** — Prints `stdout`/`stderr` from a container (the Kubernetes equivalent of `docker logs`).

### A 2-Minute Crash Course on YAML Syntax (Read This Carefully!)

Every Kubernetes manifest is written in **YAML**, a human-readable structured text format. If you learn just **four rules**, YAML will never confuse you again:

1. **Indentation uses SPACES, NEVER tabs** (conventionally **2 spaces** per nesting level). Mixing tabs or misaligning by 1 space causes a parse error.
2. **Key-value pairs (Maps)** look like `key: value` (note the space after the colon!). When a key contains nested sub-keys, leave the right side blank and indent the children by 2 spaces:
   ```yaml
   metadata:
     name: demo-web          # child of metadata (indented 2 spaces)
     labels:                 # child of metadata
       app: demo             # child of labels (indented 4 spaces)
   ```
3. **Lists (Arrays)** start each item with a **hyphen + space (`- `)**. In Kubernetes, `spec.containers` is a list because a Pod can hold multiple containers, and `ports` is a list because a container can expose multiple ports:
   ```yaml
   spec:
     containers:             # start of a list
       - name: web           # Item 1 of containers (hyphen starts the object)
         image: nginx:1.27   # another key belonging to Item 1 (aligned with `name:`)
         ports:              # start of a nested list
           - containerPort: 80
   ```
4. **EVERY Kubernetes manifest has the exact same 4 top-level keys:**
   - `apiVersion:` — which version of the Kubernetes API defines this object (`v1` for core objects like Pods, ConfigMaps, Secrets, Services; `apps/v1` for Deployments/DaemonSets; `batch/v1` for Jobs/CronJobs).
   - `kind:` — what type of object this is (`Pod`, `ConfigMap`, `Job`, etc. — case-sensitive!).
   - `metadata:` — identity and tags (`name`, `namespace`, `labels`, `annotations`).
   - `spec:` — the desired configuration ("what should Kubernetes build and run?").

### Labels vs. Annotations (A Classic Beginner Confusion)

Both live under `metadata:` as `key: value` pairs, so why does Kubernetes have two?
- **Labels (`metadata.labels`)** are indexed for **machines**. Services use labels to route network traffic; Deployments use labels to count their Pods; you use `kubectl get pods -l app=taskpulse` to filter Pods.
- **Annotations (`metadata.annotations`)** are sticky notes for **humans and external tools** (like `owner: ckad-student`, git commit hashes, or change descriptions). You **cannot** filter with `-l` on an annotation.

### The #1 `kind` Gotcha: `imagePullPolicy: IfNotPresent`

Remember how we loaded `taskpulse-api:1.0` directly into `kind`'s local `containerd` store in Module 00? It does **not** exist on public Docker Hub! If `kubelet` tries to pull it over the internet (which happens automatically if `imagePullPolicy` is `Always`, or if you use the `:latest` tag), your Pod gets stuck in **`ErrImagePull`** / **`ImagePullBackOff`**.

```yaml
❌ Risky with local kind images (if kubelet tries to pull from Docker Hub --> ErrImagePull)
image: taskpulse-api:1.0

✅ Safe — tells kubelet: "If this image is already on the node, use it right away!"
image: taskpulse-api:1.0
imagePullPolicy: IfNotPresent
```

---

### Annotated Worked Example: Complete Pod YAML for `hello-notes`

Study every line of this complete, valid Pod manifest for our fictional **`hello-notes`** web app (listening on port `9000` in namespace `demo-ns`):

```yaml
apiVersion: v1                # Core Kubernetes API group (always v1 for Pods)
kind: Pod                     # Object type: Pod
metadata:                     # Identity and tags for this Pod
  name: hello-notes           # Unique Pod name inside its namespace
  namespace: demo-ns          # Virtual workspace where this Pod will live
  labels:                     # Searchable key: value tags (used by -l selectors)
    app: hello-notes
    tier: web
    env: dev
  annotations:                # Non-searchable human/tool metadata sticky notes
    owner: demo-student
spec:                         # Desired runtime state of the Pod
  containers:                 # List of containers inside this Pod (note the `- `)
    - name: web               # Container's own name (does NOT have to match Pod name!)
      image: hello-notes:0.1  # Container image name:tag from containerd/registry
      imagePullPolicy: IfNotPresent  # Use local kind image instead of pulling online
      ports:                  # List of TCP ports this container listens on
        - containerPort: 9000 # Matches what app.py binds inside the container
```

#### Two Ways to Create That File (And Why Pros Scaffold With `kubectl run`)

1. **Method A (Starter Template):** Copy a template file (`cp starter/pod-template.yaml api-pod.yaml`) and fill in the `# TODO`s. Great while learning!
2. **Method B (CKAD Speed Scaffolding):** Ask `kubectl` to generate 80% of the YAML for you in one second using `--dry-run=client -o yaml`, redirect it to a file (`>`), and edit just the 3 lines `kubectl run` can't set:
   ```bash
   kubectl -n demo-ns run hello-notes \
     --image=hello-notes:0.1 \
     --port=9000 \
     --labels="app=hello-notes,tier=web,env=dev" \
     --dry-run=client -o yaml > hello-notes-pod.yaml
   ```
   **Why we still edit the generated file instead of omitting `--dry-run=client -o yaml`:**
   `kubectl run` automatically gives the **container** the same name as the **Pod** (`hello-notes`), and it has no flags for `annotations:` or `imagePullPolicy: IfNotPresent`. Generating the YAML file lets you tweak those 3 lines cleanly in 10 seconds and apply with `kubectl apply -f`.

---

### Mission 1: Step-by-Step Guide — Deploy the `taskpulse-api` Pod

Let's deploy **`taskpulse-api`** into namespace **`ckad-m01`** step by step using the CKAD scaffolding workflow! *(You can also inspect `starter/pod-template.yaml` at any time if you want to compare.)*

#### Step 1: Scaffold the base YAML file with `kubectl run`

Run this command from `~/ckad-lab/modules/01-pods-and-kubectl-speed`:

```bash
cd ~/ckad-lab/modules/01-pods-and-kubectl-speed

kubectl -n ckad-m01 run taskpulse-api \
  --image=taskpulse-api:1.0 \
  --port=8080 \
  --labels="app=taskpulse,tier=api,env=dev" \
  --dry-run=client -o yaml > taskpulse-api.yaml
```

Inspect what `kubectl` just generated for you:

```bash
cat taskpulse-api.yaml
```

Look how clean that is! Notice a few default fields `kubectl` included that you can ignore or remove (`dnsPolicy: ClusterFirst`, `resources: {}`, `status: {}` — older `kubectl` versions also printed `creationTimestamp: null`) — Kubernetes accepts the file either way.

#### Step 2: Edit `taskpulse-api.yaml` to add the 3 missing details

Open `taskpulse-api.yaml` in `nano` (or `vim` / VS Code):

```bash
nano taskpulse-api.yaml
```

Make these **3 targeted edits** (watch your 2-space indentation carefully!):
1. **Add `annotations:` under `metadata:`** (aligned directly under `labels:` at 2 spaces):
   ```yaml
     annotations:
       owner: ckad-student
   ```
2. **Rename the container from `taskpulse-api` to `api`** under `spec.containers`:
   ```yaml
     containers:
       - image: taskpulse-api:1.0
         name: api
   ```
3. **Add `imagePullPolicy: IfNotPresent`** right underneath `image: taskpulse-api:1.0` (indented to match `image:` and `name:`):
   ```yaml
         imagePullPolicy: IfNotPresent
   ```

<details>
<summary>Double-check your complete taskpulse-api.yaml before applying</summary>

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: taskpulse-api
  namespace: ckad-m01
  labels:
    app: taskpulse
    tier: api
    env: dev
  annotations:
    owner: ckad-student
spec:
  containers:
    - name: api
      image: taskpulse-api:1.0
      imagePullPolicy: IfNotPresent
      ports:
        - containerPort: 8080
```

</details>

Save and close the file.

> **Before You Run It — Predict!**
> Suppose you accidentally forgot to rename the container from `taskpulse-api` to `api` and already ran `kubectl apply -f taskpulse-api.yaml`. Can you just edit the YAML and re-run `kubectl apply -f taskpulse-api.yaml` to rename a container inside an already-running Pod? Guess before reading the answer below!

#### Step 3: Apply the manifest to the cluster

```bash
kubectl apply -f taskpulse-api.yaml
```

**What Kubernetes is doing right now:**
1. `kubectl` sends your YAML to `kube-apiserver`, which validates it and saves it to `etcd`.
2. `kube-scheduler` notices an unassigned Pod and picks either `ckad-lab-worker` or `ckad-lab-worker2`.
3. That node's `kubelet` finds `taskpulse-api:1.0` locally in `containerd` (thanks to `imagePullPolicy: IfNotPresent`), creates the Pod's `pause` network sandbox, and launches your `api` container as UID `1000`!

*(Answer to the prediction: Most fields on a running Pod — including container `name` — are **immutable**. If you ever need to change a container name on a standalone Pod, delete it first with `kubectl -n ckad-m01 delete pod taskpulse-api --force` and then re-apply!)*

#### Watch What's Happening Under the Hood

Check status, read the scheduling Events timeline, query the live HTTP server inside the container, and check logs:

```bash
# Check Pod status, IP address, worker node, and labels
kubectl -n ckad-m01 get pod taskpulse-api -o wide --show-labels

# Read the full Pod spec + scheduling Events timeline at the bottom
kubectl -n ckad-m01 describe pod taskpulse-api

# Talk to the live HTTP server from inside the container (`-c api` selects container `api`)
kubectl -n ckad-m01 exec taskpulse-api -c api -- \
  python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/').read().decode())"

# Inspect stdout logs
kubectl -n ckad-m01 logs taskpulse-api -c api
```

**What healthy output looks like:**
- `get pod` shows `READY 1/1`, `STATUS Running`, a cluster IP (e.g. `10.244.x.x`), and labels `app=taskpulse,env=dev,tier=api`.
- The HTTP `GET /` prints JSON containing `"version": "1.0"` and `"hostname": "taskpulse-api"` — notice how Kubernetes automatically set the Pod's `uts` hostname to the Pod name!
- `kubectl logs` prints the `[taskpulse-api v1.0]` request line.

---

## Part 2: One-Shot Pods, `restartPolicy`, and the `command` vs `args` Trap *(~25 min)*

> [!NOTE]
> **Vocabulary Box — Pod Lifecycle, Restarts & Startup Overrides**
> - **`restartPolicy`** — Controls what `kubelet` does after a container exits:
>   - `Always` *(default)* — always restart the container forever (ideal for web servers).
>   - `OnFailure` — restart only if the process exits with a non-zero error code (`exit 1`).
>   - `Never` — never restart once the container stops (ideal for one-shot tasks).
> - **Pod Phase (`status.phase`)** — The high-level lifecycle state of a Pod: `Pending` (scheduling/pulling), `Running` (at least one container is alive), `Succeeded` (all containers exited `0` cleanly), or `Failed` (at least one container exited non-zero).
> - **`CrashLoopBackOff`** — A status meaning a container keeps exiting and restarting repeatedly, so `kubelet` inserts an exponentially growing pause (10s, 20s, 40s...) before restarting it again.
> - **`command` vs. `args`** — Kubernetes's YAML equivalents for Dockerfile `ENTRYPOINT` and `CMD`:
>   - `spec.containers[].command` **replaces** Dockerfile `ENTRYPOINT`.
>   - `spec.containers[].args` **replaces** Dockerfile `CMD` (passing new flags to the existing `ENTRYPOINT`).

### Deep Dive: Pod Lifecycle & Two Classic CKAD Traps

Not every container is a forever-running HTTP server. Sometimes you want to run a short script (like a batch check or migration) **once** and let it exit cleanly.

Every Pod moves through a simple lifecycle (`status.phase`):

```text
  Pending  ──▶  Running  ──▶  Succeeded  (exit code 0, restartPolicy: Never/OnFailure)
                    │
                    └──────▶  Failed     (exit code != 0, restartPolicy: Never)
```

Two classic traps catch almost every beginner launching a one-shot Pod:

**Trap 1: Forgetting `restartPolicy: Never`.**
Pods default to `restartPolicy: Always`. If a 1-second worker script finishes cleanly (`exit 0`) while `restartPolicy: Always` is set, `kubelet` thinks "Hey, it stopped — better restart it!" So it runs again, exits `0`, restarts again... and quickly enters **`CrashLoopBackOff`**! Always set `restartPolicy: Never` (or `OnFailure`) for one-shot tasks.

**Trap 2: Confusing `command` and `args` (and `--` vs. `--command --`).**
Remember how we built `taskpulse-worker:1.0` in Module 00?
- `ENTRYPOINT ["python3", "/app/worker.py"]`  ← maps to Kubernetes **`command`**
- `CMD ["--mode=process"]`  ← maps to Kubernetes **`args`**

Look what happens if you accidentally put CLI flags in `command:` instead of `args:`:

```yaml
❌ Broken — replaces ENTRYPOINT! Linux tries to execute a program literally named "--mode=process"!
command:
  - "--mode=process"
  - "--sleep=1"

✅ Fixed — keeps ENTRYPOINT (python3 /app/worker.py) and swaps only the CLI flags!
args:
  - "--mode=process"
  - "--sleep=1"
```

And in `kubectl run`, there is a subtle flag difference to remember:
- `kubectl run mypod --image=myimg -- --flag1 --flag2` (bare `--`) puts `--flag1 --flag2` into **`args:`**.
- `kubectl run mypod --image=myimg --command -- /bin/sh -c "echo hi"` (`--command --`) puts `/bin/sh -c "echo hi"` into **`command:`**.

---

### Annotated Worked Example: One-Shot Pod YAML for `demo-cli`

Here is a complete one-shot Pod for our fictional `demo-cli:1.0` image (whose `ENTRYPOINT` is `["python3", "/app/cli.py"]`):

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: demo-once                 # Pod name
  namespace: demo-ns              # Namespace
spec:
  restartPolicy: Never            # Do NOT restart after the script exits 0!
  containers:
    - name: cli                   # Container name
      image: demo-cli:1.0         # Uses ENTRYPOINT ["python3", "/app/cli.py"]
      imagePullPolicy: IfNotPresent
      args:                       # Replaces CMD only -> runs: python3 /app/cli.py --action=status --delay=1
        - "--action=status"
        - "--delay=1"
```

---

### Mission 2: Step-by-Step Guide — Run the One-Shot `taskpulse-check` Pod

Let's launch **`taskpulse-check`** in namespace **`ckad-m01`** using `taskpulse-worker:1.0` so it runs `--mode=process --sleep=1` once and finishes cleanly in phase **`Succeeded`**.

#### Step 1: Scaffold `taskpulse-check.yaml` using `kubectl run`

Notice the `--restart=Never` flag and the bare `--` before the worker flags (so they land in `args:`, NOT `command:`):

```bash
kubectl -n ckad-m01 run taskpulse-check \
  --image=taskpulse-worker:1.0 \
  --restart=Never \
  --dry-run=client -o yaml \
  -- --mode=process --sleep=1 > taskpulse-check.yaml
```

#### Step 2: Inspect and add `imagePullPolicy: IfNotPresent`

Open `taskpulse-check.yaml`:

```bash
nano taskpulse-check.yaml
```

Verify three things inside the file:
1. `spec.restartPolicy` is `Never`.
2. Under `spec.containers[0]`, you see `args:` (NOT `command:`) containing `- --mode=process` and `- --sleep=1`.
3. Add **`imagePullPolicy: IfNotPresent`** directly underneath `image: taskpulse-worker:1.0`!

<details>
<summary>Double-check your complete taskpulse-check.yaml</summary>

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: taskpulse-check
  namespace: ckad-m01
spec:
  restartPolicy: Never
  containers:
    - name: taskpulse-check
      image: taskpulse-worker:1.0
      imagePullPolicy: IfNotPresent
      args:
        - "--mode=process"
        - "--sleep=1"
```

</details>

Save and close the file.

> **Before You Run It — Predict!**
> After `taskpulse-check` finishes its 1-second batch job cleanly, what word will `kubectl -n ckad-m01 get pods` display in the `STATUS` column — `Succeeded` or `Completed`? And what will `-o jsonpath='{.status.phase}'` print? Take a guess!

#### Step 3: Apply and watch it complete

```bash
kubectl apply -f taskpulse-check.yaml
sleep 3
```

#### Watch What's Happening Under the Hood

```bash
kubectl -n ckad-m01 get pod taskpulse-check
kubectl -n ckad-m01 logs taskpulse-check
kubectl -n ckad-m01 get pod taskpulse-check -o jsonpath='{.status.phase}{"\n"}'
```

**What healthy output looks like:**
- `kubectl get pod` shows `READY 0/1`, `STATUS Completed`, `RESTARTS 0`.
- `kubectl logs` prints `Starting batch work (duration=1.0s)...` followed by `Batch item processed successfully.`
- `jsonpath='{.status.phase}'` prints **`Succeeded`**!
- *(Did your prediction match? `kubectl get pods` displays the container's termination reason `Completed`, while the underlying Kubernetes API field `status.phase` is `Succeeded`!)*

---

## Part 3: Extracting Cluster Data Like an Exam Pro *(~15 min)*

> [!NOTE]
> **Vocabulary Box — Fast `kubectl` Querying & Formatting Flags**
> - **`--sort-by=<jsonpath>`** — Sorts `kubectl get` rows by any field inside the object's JSON (e.g., `--sort-by=.metadata.name` sorts alphabetically by name; `--sort-by=.metadata.creationTimestamp` sorts oldest-to-newest).
> - **JSONPath (`-o jsonpath='...'`)** — A compact dot-path query (like `{.status.phase}`) for extracting exact values out of a resource's JSON structure.
> - **`-o custom-columns=<HEADER>:<jsonpath>,...`** — Prints a tidy custom table using only the columns you ask for (e.g., `NAME:.metadata.name,STATUS:.status.phase`).
> - **`--no-headers`** — Hides the top column title row (`NAME   STATUS`) from `kubectl get` output — handy when counting lines with `wc -l`.
> - **`kubectl explain <resource.field>`** — Built-in offline documentation showing every valid YAML/JSON field name and description (e.g., `kubectl explain pod.status`).

### Deep Dive: How to Never Memorize Field Names

A very common CKAD exam question doesn't ask you to create any Pod at all — it asks you to **query the cluster**, sort or format the output, and save it to a file in `/tmp`.

The secret? **Never guess JSON field paths.** Every Kubernetes object is just a JSON document, and you have two built-in tools to see the exact field names anytime:

```bash
# Option 1: Built-in offline reference manual (works on the real exam!)
kubectl explain pod.metadata
kubectl explain pod.status

# Option 2: Inspect the real JSON of an existing Pod
kubectl -n ckad-m01 get pod taskpulse-api -o json | head -n 30
```

Once you see that the Pod name is at `.metadata.name` and its phase is at `.status.phase`, you can plug those exact dot-paths into `--sort-by` and `-o custom-columns`!

### Worked Example: Building a Sorted Custom Table

Suppose you want to list all Pods in namespace `demo-ns`, sorted alphabetically by name, showing only `NAME`, `STATUS`, and `NODE`, and save it to `/tmp/demo-pods.txt`:

```bash
kubectl -n demo-ns get pods \
  --sort-by=.metadata.name \
  -o custom-columns=NAME:.metadata.name,STATUS:.status.phase,NODE:.spec.nodeName \
  > /tmp/demo-pods.txt
#  │
#  └─ standard bash redirection writes the command's stdout directly to a file!
```

That produces a crisp, deterministic table like:
```text
NAME          STATUS      NODE
demo-once     Succeeded   ckad-lab-worker2
hello-notes   Running     ckad-lab-worker
```

---

### Mission 3: Step-by-Step Guide — Export a Sorted Pod Inventory to `/tmp/m01-pods.txt`

Let's query all Pods in **`ckad-m01`**, sorted alphabetically by Pod name, displaying `NAME` and `STATUS`, and save the result to **`/tmp/m01-pods.txt`**.

#### Step 1: Preview the command in your terminal first

Before redirecting to a file, run the query directly so you can see the table with your own eyes:

```bash
kubectl -n ckad-m01 get pods \
  --sort-by=.metadata.name \
  -o custom-columns=NAME:.metadata.name,STATUS:.status.phase
```

**What healthy output looks like:**
```text
NAME              STATUS
taskpulse-api     Running
taskpulse-check   Succeeded
```
*(Note: Plain `kubectl -n ckad-m01 get pods --sort-by=.metadata.name` also works and passes `verify.sh`, displaying `Running` and `Completed`, while `-o custom-columns=...` is a great habit to practice for CKAD!)*

#### Step 2: Save the output to `/tmp/m01-pods.txt` and inspect the file

```bash
kubectl -n ckad-m01 get pods \
  --sort-by=.metadata.name \
  -o custom-columns=NAME:.metadata.name,STATUS:.status.phase \
  > /tmp/m01-pods.txt

cat /tmp/m01-pods.txt
```

Confirm both `taskpulse-api` (`Running`) and `taskpulse-check` (`Succeeded`) appear in alphabetical order!

---

## Verify & Lock It In *(~10 min)*

Run the automated verifier to check your namespace, Pod specs, labels, annotation, live HTTP response, one-shot `Succeeded` phase, and `/tmp/m01-pods.txt`:

```bash
cd ~/ckad-lab/modules/01-pods-and-kubectl-speed
./verify.sh
```

Once every check is green, compare your YAML files and commands with [solution/solution.md](solution/solution.md).

### Teach It Back (Quick Active Recall)

1. **You want to put two containers inside the same Pod: a web server listening on port `8080` and a tiny health-checker container that also listens on port `8080`. What happens when the Pod starts?**
   <details><summary>Check your explanation</summary>
   The second container crashes with an "address already in use" bind error. All containers inside a Pod share one Linux network namespace (<code>net</code>) and IP, so port <code>8080</code> can only be bound by one process at a time.
   </details>

2. **A teammate runs a 5-second database migration script inside a standalone Pod and forgets to set `restartPolicy`. Ten minutes later, `kubectl get pods` shows `CrashLoopBackOff` even though the script exited with code `0`. Why?**
   <details><summary>Check your explanation</summary>
   Pods default to <code>restartPolicy: Always</code>. Even on exit code <code>0</code>, kubelet keeps restarting the container forever, quickly hitting exponential backoff (<code>CrashLoopBackOff</code>). One-shot Pods need <code>restartPolicy: Never</code> (or <code>OnFailure</code>).
   </details>

3. **When should you put `owner=platform-team` in a Label vs. an Annotation, and how does `--dry-run=client -o yaml` help you during an exam?**
   <details><summary>Check your explanation</summary>
   Use <strong>Labels</strong> when Kubernetes controllers, Services, or <code>kubectl -l</code> need to select/filter the object; use <strong>Annotations</strong> for non-identifying human/tool metadata like owner info or build notes. <code>--dry-run=client -o yaml</code> scaffolds clean YAML boilerplate locally in milliseconds so you only edit the few custom fields.
   </details>

**Up next →** Right now `taskpulse-api` has hardcoded defaults, no API secret, and forgets every task the moment it restarts. In **Module 02**, we plug in **ConfigMaps**, **Secrets**, and **PersistentVolumes** — without rebuilding the Docker image once.
