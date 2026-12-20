# Module 04 — Deployments & Release Strategies

> Namespace: `ckad-m04` · ⏱ Estimated Duration: **~2h 15m** · CKAD: Application Deployment (20%) · Reference: [Plain-English Glossary](../../docs/glossary.md)

## The Problem Today *(~5 min)*

In **Module 03**, you mastered multi-container Pods, init containers, Jobs, CronJobs, and DaemonSets. TaskPulse's supporting jobs are humming — and now **`taskpulse-api:2.0`** is finally ready to ship.

There's just one catch: if you run bare Pods, upgrading means deleting the old Pod and leaving users staring at connection errors while the new one boots. Even worse, what if `2.0` has a broken image tag or a surprise bug? You can't afford a 3 AM outage. Today you'll put TaskPulse under real **Deployment** control and practice the three release strategies every Kubernetes engineer (and CKAD candidate) needs in muscle memory: **Rolling Updates**, **Blue/Green**, and **Canary**.

### Spin Up Your Lab First

Run `setup.sh` to create namespace `ckad-m04` and seed the baseline Blue environment you'll need in Part 2 (in `kubectl`, `deploy` = Deployments, `rs` = ReplicaSets, and `svc` = Services):

```bash
cd ~/ckad-lab/modules/04-deployments-and-strategies
./setup.sh
kubectl -n ckad-m04 get deploy,rs,pods,svc --show-labels
```

You should see `taskpulse-blue` (2 Pods) and `taskpulse-bg-svc` waiting quietly in the background. Leave them alone until Part 2 — first, let's master how Deployments perform zero-downtime rolling updates under the hood.

---

## Part 1: Rolling Updates & Your Instant Undo Button *(~45 min)*

> [!NOTE]
> **Vocabulary Box — New Terms in Part 1**
> - **`ReplicaSet` (`rs`)** — A background controller whose only job is making sure *N* identical copies of a Pod are running at all times.
> - **`Deployment` (`deploy`)** — A higher-level manager that creates and swaps ReplicaSets so you can upgrade or roll back your app without downtime.
> - **`RollingUpdate`** — The default Deployment strategy that replaces old Pods with new ones gradually, a few at a time, so users stay connected.
> - **`Recreate`** — An alternative Deployment strategy that deletes *all* old Pods before starting any new ones (causes brief downtime; used only when two versions cannot share a resource like an exclusive single-node `ReadWriteOnce` disk).
> - **`maxSurge`** — How many *extra* Pods above your desired `replicas` count can run temporarily while new Pods boot during a rolling update (integer or `%`).
> - **`maxUnavailable`** — How many Pods are allowed to be offline or not Ready during a rolling update (`0` guarantees you never drop below full capacity).
> - **Rollout Revision** — A numbered history snapshot (`1`, `2`, `3`…) created every time you change a Deployment's `.spec.template` (kept up to `revisionHistoryLimit`, default `10`).
> - **`pod-template-hash`** — A short fingerprint label Kubernetes computes from `.spec.template` and stamps onto a ReplicaSet and its Pods so each revision's Pods stay cleanly grouped.
> - **`kubectl rollout status / history / undo`** — Your rollout control panel: `status` watches an update complete, `history` lists past revisions, and `undo` reverts to an earlier revision.
> - **`kubernetes.io/change-cause`** — An optional Deployment annotation that saves a human-readable note (like `"Upgrade to v2.0"`) in the `CHANGE-CAUSE` column of `kubectl rollout history`.
>
> *Need a refresher on earlier terms? Check the [Plain-English Glossary](../../docs/glossary.md).*

### How Deployments & ReplicaSets Actually Work Under the Hood

If you come from Linux, think of running a bare `Pod` like starting a process manually in a terminal without `systemd`: if the machine reboots or the process dies, nothing brings it back — and upgrading it means killing the old process and starting a new one, causing a visible gap in service.

Kubernetes solves this with a **two-layer management hierarchy**:

1. **Layer 1 — `ReplicaSet` (the headcount watcher):** A `ReplicaSet` runs a simple reconciliation loop: *"Count all Pods matching my label selector. Too few? Create more from my Pod template. Too many? Delete the extras."* It keeps *N* copies alive if a node dies, **but it doesn't know how to upgrade an app from v1 to v2**.
2. **Layer 2 — `Deployment` (the shift manager):** A `Deployment` manages **ReplicaSets**, not Pods directly. Think of it as a **shift manager** swapping the morning crew (`ReplicaSet v1`) for the afternoon crew (`ReplicaSet v2`) without ever locking the front doors.

```mermaid
flowchart TD
    D["Deployment: taskpulse-api<br/>(desired: 3 replicas, v2.0)"]
    RS1["ReplicaSet: taskpulse-api-6f8b9c<br/>(v1.0 — scaled to 0, kept for rollback)"]
    RS2["ReplicaSet: taskpulse-api-7c4d2a<br/>(v2.0 — scaled to 3, serving traffic)"]
    P1["Pod (v2.0)<br/>pod-template-hash=7c4d2a"]
    P2["Pod (v2.0)<br/>pod-template-hash=7c4d2a"]
    P3["Pod (v2.0)<br/>pod-template-hash=7c4d2a"]

    D -->|manages| RS1
    D -->|manages| RS2
    RS2 -->|owns| P1
    RS2 -->|owns| P2
    RS2 -->|owns| P3
```

#### Why `.spec.template` Changes Create a New ReplicaSet (and Scaling Does Not)

Inside every Deployment manifest there is a nested section called **`.spec.template`** — that's the blueprint for your Pods (container image, ports, environment variables, probes, labels).

Here is what the Deployment controller does whenever you edit a Deployment:

- **If you change ANYTHING inside `.spec.template`** (e.g., `image: taskpulse-api:1.0` → `2.0`, adding an env var, tweaking a label):
  1. The Deployment controller computes a deterministic hash of the entire `.spec.template` (for example, `7c4d2a`).
  2. It stamps that hash onto a brand-new `ReplicaSet` named `taskpulse-api-7c4d2a` with the label `pod-template-hash: 7c4d2a` and increments the rollout revision (`1` → `2`).
  3. It gradually scales the **new** ReplicaSet **up** while scaling the **old** ReplicaSet **down**.
- **If you only change `.spec.replicas`** (e.g., `kubectl scale deploy/taskpulse-api --replicas=5`):
  - `.spec.template` did not change, so its hash is identical! Kubernetes simply tells the **existing active ReplicaSet** to run 5 Pods instead of 3. **No new ReplicaSet and no new revision are created.**

#### Why Old ReplicaSets Stay Parked at `0` Replicas

Notice in the diagram above that `RS1` (`v1.0`) was **not deleted** when `v2.0` finished — it stays parked at `0` replicas! Why?

Because each parked ReplicaSet holds the **exact historical `.spec.template`** of an older revision (by default, Kubernetes retains the last `spec.revisionHistoryLimit: 10` old ReplicaSets). When you run `kubectl rollout undo`, Kubernetes doesn't have to guess what `v1.0` looked like — it simply copies the `.spec.template` from the previous ReplicaSet, promotes that older ReplicaSet to the **newest revision number**, and smoothly scales it right back up while scaling the broken ReplicaSet down to `0`!

### Exact Step-by-Step Math of `maxSurge` & `maxUnavailable`

By default, a Deployment uses **`strategy.type: RollingUpdate`** (the alternative, **`Recreate`**, deletes *all* old Pods first and only starts new Pods once every old Pod is gone — causing brief downtime, used only when two versions cannot run simultaneously, such as sharing an exclusive `ReadWriteOnce` disk lock).

Two knobs under `spec.strategy.rollingUpdate` control the exact pace and safety of a `RollingUpdate` (both accept either a whole integer like `1` or a percentage like Kubernetes' default `25%`):

- **`maxSurge`**: Maximum number of **extra** Pods allowed *above* `spec.replicas` during the rollout. *(Percentages round **up** — e.g., `25%` of `3` = `0.75` → rounds up to `1`.)*
- **`maxUnavailable`**: Maximum number of Pods allowed to be **not Ready** (missing or still booting) during the rollout. *(Percentages round **down** — e.g., `25%` of `3` = `0.75` → rounds down to `0`.)*

Those two numbers define two ironclad guardrails that the Deployment controller never violates:

```text
Max total Pods allowed  = replicas + maxSurge
Min Ready Pods required = replicas - maxUnavailable
```

Let's trace **`replicas: 3`, `maxSurge: 1`, `maxUnavailable: 0`** step by step:

```text
Guardrails:
  Max total Pods allowed  = 3 + 1 = 4   (never more than 4 Pods existing at once)
  Min Ready Pods required = 3 - 0 = 3   (NEVER drop below 3 healthy Ready Pods!)

Step 0: [v1] [v1] [v1]                     -> 3 Ready (v1), 3 total
Step 1: [v1] [v1] [v1] [v2-booting]        -> Surge +1 (4 total). Controller WAITS until v2 is Ready!
Step 2: [v1] [v1]      [v2] [v2-booting]   -> Now 4 are Ready -> safe to kill 1 v1 & start next v2
Step 3: [v1]           [v2] [v2] [v2-boot] -> 1 more v2 Ready -> kill 2nd v1 & start 3rd v2
Step 4:                [v2] [v2] [v2]      -> 3rd v2 Ready -> kill last v1. Done! Zero capacity dip!
```

Compare that with **`replicas: 4`, `maxSurge: 25%` (= 1), `maxUnavailable: 25%` (= 1)**:
- Max total = `4 + 1 = 5`, Min Ready = `4 - 1 = 3`.
- Kubernetes can immediately kill `1` old Pod (dropping to `3` Ready) *and* start `2` new Pods at the same time (`3 old + 2 new = 5 total`) — faster rollout, at the cost of temporarily running at 75% capacity.

> **Exam Trap — Incompatible Strategy Fields:**
> ```yaml
> # ❌ Broken: Kubernetes rejects rollingUpdate settings under Recreate
> #    (and also rejects maxSurge: 0 + maxUnavailable: 0, because 0 Pods could ever change!)
> strategy:
>   type: Recreate
>   rollingUpdate:
>     maxSurge: 1
>
> # ✅ Fixed: Recreate stands alone; RollingUpdate owns maxSurge & maxUnavailable
> strategy:
>   type: RollingUpdate
>   rollingUpdate:
>     maxSurge: 1
>     maxUnavailable: 0
> ```

> **Before You Run It — Predict!**
> With `replicas: 3`, `maxSurge: 1`, and `maxUnavailable: 0`, suppose you accidentally roll out a nonexistent image tag `taskpulse-api:9.9`.
> **Will TaskPulse users see downtime? How many healthy `2.0` Pods remain running?**
> Lock in your answer — you're about to prove it live in Mission 1!

---

### Worked Example (Read This First!): Annotated Zero-Downtime Deployment

Before touching TaskPulse, study this complete, line-by-line annotated Deployment for a small parallel demo app called **`demo-web`**. Every line you'll need for Mission 1 follows this exact shape and indentation:

```yaml
apiVersion: apps/v1                          # <-- Deployments always live in the apps/v1 API group
kind: Deployment                             # <-- Tells Kubernetes to manage ReplicaSets for us
metadata:
  name: demo-web                             # <-- Name of the Deployment object
  namespace: default                         # <-- Which namespace to create it in
  annotations:                               # <-- Optional human-readable metadata
    kubernetes.io/change-cause: "v1.0 init"  # <-- Shows up in `kubectl rollout history`!
spec:
  replicas: 3                                # <-- Desired number of identical Pods
  strategy:                                  # <-- How to swap old Pods for new Pods on update
    type: RollingUpdate                      # <-- Gradual swap (alternative: Recreate)
    rollingUpdate:                           # <-- Only allowed when type is RollingUpdate
      maxSurge: 1                            # <-- Allow 1 extra Pod during rollout (max 4 total)
      maxUnavailable: 0                      # <-- Never drop below 3 Ready Pods (zero dip!)
  selector:                                  # <-- Tells Deployment which Pods belong to it
    matchLabels:                             # <-- IMMUTABLE after creation! Must match template labels
      app: demo-web                          # <-- Key-value label filter
  template:                                  # <-- Pod blueprint (editing ANY line here creates a new RS!)
    metadata:
      labels:
        app: demo-web                        # <-- Must contain every key-value in selector.matchLabels
    spec:
      containers:
        - name: web                          # <-- Container name (used in `kubectl set image ... web=...`)
          image: nginx:1.25                  # <-- Container image & tag
          imagePullPolicy: IfNotPresent      # <-- Use local image if already cached on the node
          ports:
            - containerPort: 80              # <-- Port the app listens on inside the container
```

And here is the exact CLI lifecycle for rolling forward, inspecting history, and rolling back:

```bash
# 1. Create the Deployment and watch it reach 3/3 Ready
kubectl apply -f demo-web.yaml
kubectl rollout status deploy/demo-web

# 2. Roll forward container 'web' to a new image (creates Revision 2 & a new ReplicaSet!)
kubectl set image deploy/demo-web web=nginx:1.26
kubectl annotate deploy/demo-web kubernetes.io/change-cause="Upgrade to nginx 1.26" --overwrite
kubectl rollout status deploy/demo-web

# 3. Inspect past revisions
kubectl rollout history deploy/demo-web

# 4. Undo to the previous revision (or add --to-revision=1 for a specific one)
kubectl rollout undo deploy/demo-web
kubectl rollout status deploy/demo-web
```

---

### Mission 1: Zero-Downtime Rolling Update & Rollback Drill

Let's apply that exact pattern to **`taskpulse-api`** in namespace **`ckad-m04`**. Here is what `verify.sh` will check at the end of Mission 1:
- Deployment **`taskpulse-api`** exists in **`ckad-m04`** with **`3`** Ready replicas
- Container named **`api`** running **`taskpulse-api:2.0`** (`imagePullPolicy: IfNotPresent`, port `8080`)
- Strategy **`RollingUpdate`** with **`maxSurge: 1`** and **`maxUnavailable: 0`**
- Rollout revision is **`>= 2`** (proving you deployed `1.0` first and rolled forward!)

Follow these steps in order:

#### Step 1 — Copy and Complete the Starter Manifest (`1.0`)

Start from the provided skeleton file `starter/taskpulse-api-todo.yaml` so you don't start from a blank editor:

```bash
cp starter/taskpulse-api-todo.yaml taskpulse-api.yaml
cat taskpulse-api.yaml
```

Open `taskpulse-api.yaml` in your editor (`nano taskpulse-api.yaml` or `vim taskpulse-api.yaml`) and make these two edits (you can also add the `kubernetes.io/change-cause` annotation under `metadata:` so your rollout history looks crisp):
1. Change `replicas: 0` → **`replicas: 3`**
2. Under `strategy:`, add `type: RollingUpdate` and `rollingUpdate:` with `maxSurge: 1` and `maxUnavailable: 0`.

When finished, your `taskpulse-api.yaml` should look like this:

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: taskpulse-api
  namespace: ckad-m04
  annotations:
    kubernetes.io/change-cause: "Initial release taskpulse-api:1.0"
spec:
  replicas: 3                    # <-- Updated from 0 to 3
  strategy:
    type: RollingUpdate          # <-- Gradual zero-downtime replacement
    rollingUpdate:
      maxSurge: 1                # <-- Up to 4 Pods temporarily during rollout
      maxUnavailable: 0          # <-- Always keep at least 3 healthy Pods
  selector:
    matchLabels:
      app: taskpulse-api
  template:
    metadata:
      labels:
        app: taskpulse-api
    spec:
      containers:
        - name: api              # <-- Exact container name!
          image: taskpulse-api:1.0
          imagePullPolicy: IfNotPresent
          ports:
            - containerPort: 8080
```

Apply it and wait until all 3 `1.0` Pods are Ready:

```bash
kubectl apply -f taskpulse-api.yaml
kubectl -n ckad-m04 rollout status deploy/taskpulse-api
```

**Healthy checkpoint:** You should see `deployment "taskpulse-api" successfully rolled out` and `3/3` Ready Pods in `kubectl -n ckad-m04 get deploy,rs,pods -l app=taskpulse-api`.

#### Step 2 — Roll Forward to `taskpulse-api:2.0`

Now trigger a real rolling update by changing the image of container **`api`** from `1.0` to `2.0`:

```bash
kubectl -n ckad-m04 set image deploy/taskpulse-api api=taskpulse-api:2.0
kubectl -n ckad-m04 annotate deploy/taskpulse-api kubernetes.io/change-cause="Upgrade to taskpulse-api:2.0" --overwrite
kubectl -n ckad-m04 rollout status deploy/taskpulse-api
```

Check your ReplicaSets and revision history:

```bash
kubectl -n ckad-m04 get rs -l app=taskpulse-api
kubectl -n ckad-m04 rollout history deploy/taskpulse-api
```

**Healthy checkpoint:** You should see **two** ReplicaSets — the old `1.0` ReplicaSet parked at `DESIRED: 0` and the new `2.0` ReplicaSet at `DESIRED: 3, READY: 3` — and revisions `1` and `2` in `rollout history`.

#### Step 3 — Intentional Break (`9.9`) & Instant Rollback Drill

Now test your prediction! Push the nonexistent image tag `taskpulse-api:9.9`:

```bash
kubectl -n ckad-m04 set image deploy/taskpulse-api api=taskpulse-api:9.9
sleep 5
kubectl -n ckad-m04 get rs,pods -l app=taskpulse-api
```

Look closely at the output! Notice there are **4 Pods total**: **3 healthy `2.0` Pods still `1/1 Running`** and **1 new `9.9` surge Pod stuck in `ErrImagePull`/`ImagePullBackOff`**. Because `maxUnavailable: 0` forbids losing any healthy Pod, the bad release automatically froze before hurting users!

Now hit your instant undo button to roll cleanly back to `2.0`:

```bash
kubectl -n ckad-m04 rollout undo deploy/taskpulse-api
kubectl -n ckad-m04 rollout status deploy/taskpulse-api
```

#### Your Turn (Small Tweak)

Inspect the exact Pod template stored inside Revision 2 (before the bad push) using `--revision=2`:

```bash
kubectl -n ckad-m04 rollout history deploy/taskpulse-api --revision=2
```

Notice how Kubernetes preserved the container name, image, and port of that historical revision inside its ReplicaSet!

#### Watch What's Happening Under the Hood

```bash
kubectl -n ckad-m04 get deploy,rs -l app=taskpulse-api
kubectl -n ckad-m04 rollout history deploy/taskpulse-api
kubectl -n ckad-m04 describe deploy taskpulse-api | grep -E "StrategyType|RollingUpdateStrategy|Image:"
```

> **Wait — why does that happen?**
> 1. **Zero downtime during the `9.9` break:** Because `maxUnavailable: 0` forbids dropping below 3 healthy Pods, Kubernetes created 1 surge Pod for `9.9`, watched it stall in `ErrImagePull`/`ImagePullBackOff` *(the status Kubernetes shows when an image tag can't be pulled — explored deeply in Module 05)*, and refused to kill *any* of your 3 working `2.0` Pods!
> 2. **Why did `rollout undo` bump the revision number *up* (to revision 4) instead of down?** Kubernetes never rewrites history. Rolling back promotes the older `2.0` ReplicaSet to the *newest* revision number (`4`), while scaling the broken `9.9` ReplicaSet (revision `3`) down to `0`.

---

## Part 2: Blue/Green Releases — Flipping the Doorway Sign *(~35 min)*

> [!NOTE]
> **Vocabulary Box — New Terms in Part 2**
> - **Blue/Green Deployment** — A release strategy where you run two complete, parallel environments (`blue` = current live version, `green` = new version) side by side and switch 100% of traffic over in one instant flip.
> - **Service Selector Swap** — Editing the `spec.selector` labels on a Kubernetes `Service` (the stable front-door address) so it stops pointing at `blue` Pods and points at `green` Pods instead.
> - **Cutover** — The exact moment live traffic switches from the old version (`blue`) to the new version (`green`).
> - **Strategic Merge Patch (`kubectl patch`)** — A one-line command that surgically updates just a few specified fields on a live Kubernetes object without replacing the entire manifest.
> - **`EndpointSlice` & `kube-proxy`** *(preview of Module 07)* — An `EndpointSlice` is the live list of Ready Pod IP addresses behind a `Service`; `kube-proxy` is the networking agent on every node that turns that list into real traffic-routing rules.
>
> *Need a refresher on earlier terms? Check the [Plain-English Glossary](../../docs/glossary.md).*

### Why Blue/Green Isn't a Built-In Kubernetes `Kind`

If you search `kubectl api-resources`, you won't find `kind: BlueGreenDeployment`. Why not?

Because Kubernetes is built from small, composable building blocks that fit together like LEGO bricks:
- A **`Deployment`** owns Pods of *one* version (and keeps them healthy).
- A **`Service`** provides one stable DNS name and IP address (`taskpulse-bg-svc`), and decides which Pods receive traffic purely by matching a **label selector** (`spec.selector`).

That loose coupling makes Blue/Green effortless! Picture running **two identical restaurant kitchens** side by side:
- **`blue`** (`v1.0`) is serving every customer right now (`app=taskpulse-bg, slot=blue`).
- **`green`** (`v2.0`) boots up quietly next door (`app=taskpulse-bg, slot=green`) so you can verify it's healthy with **zero** live user traffic.

Customers enter through one front door (`Service: taskpulse-bg-svc`). When `green` is proven healthy, you don't touch `blue` at all — you just **flip the doorway sign** (`spec.selector.slot`) from `blue` to `green`.

Inside Kubernetes, here is what happens within milliseconds of that single edit:
1. You update `taskpulse-bg-svc`'s `spec.selector` to `app: taskpulse-bg, slot: green`.
2. The **EndpointSlice controller** immediately notices the selector change, removes the `blue` Pod IPs from the Service's `EndpointSlice`, and inserts the `green` Pod IPs.
3. **`kube-proxy`** on every node watches that `EndpointSlice` change and rewrites local routing rules so 100% of new connections go straight to `green`.

If anything smells wrong a minute later, you flip the sign right back to `slot: blue` in one second because `blue` is still warm! *(The trade-off: you temporarily pay for 2× the compute capacity while both kitchens run, and any shared database schema must stay compatible with both versions during cutover.)*

```text
                  ┌──────────────────────────┐
                  │ Service: taskpulse-bg-svc│
                  │ selector:                │
                  │   app: taskpulse-bg      │
                  │   slot: blue  ──► green  │  ◄── atomic cutover!
                  └──────┬────────────┬──────┘
                (before) │            │ (after)
                         ▼            ▼
         ┌───────────────────┐    ┌───────────────────┐
         │ taskpulse-blue    │    │ taskpulse-green   │
         │ v1.0 (2 replicas) │    │ v2.0 (2 replicas) │
         │ app=taskpulse-bg  │    │ app=taskpulse-bg  │
         │ slot=blue         │    │ slot=green        │
         └───────────────────┘    └───────────────────┘
```

> **Exam Trap — Dropping a Label During Selector Edits:**
> ```yaml
> # ❌ Broken: accidentally replaced spec.selector with ONLY slot: green
> #    (also never flip traffic before green Pods are actually Ready!)
> selector:
>   slot: green
>
> # ✅ Fixed: keep BOTH app and slot in the Service selector
> selector:
>   app: taskpulse-bg
>   slot: green
> ```

---

### Worked Example (Read This First!): Annotated Blue/Green Manifest & Patch

Suppose a parallel demo app **`demo-blue`** is already running behind **`demo-svc`** (which selects `app: demo-bg, slot: blue`). Here is how you create the Green Deployment and perform the atomic cutover:

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: demo-green               # <-- Separate Deployment (does NOT replace demo-blue!)
  namespace: default
  labels:
    app: demo-bg                 # <-- Shared app label
    slot: green                  # <-- Identifies this parallel environment as "green"
spec:
  replicas: 2                    # <-- Match production capacity before switching traffic
  selector:
    matchLabels:
      app: demo-bg               # <-- Owns ONLY green Pods (never touches blue Pods!)
      slot: green
  template:
    metadata:
      labels:
        app: demo-bg             # <-- Must match selector.matchLabels AND Service selector
        slot: green
    spec:
      containers:
        - name: web
          image: nginx:1.26      # <-- New v2 image
          imagePullPolicy: IfNotPresent
          ports:
            - containerPort: 80
```

Then, **only after** `demo-green` is `2/2 Ready`, flip the Service selector with `kubectl patch`:

```bash
# Wait until green is 100% Ready BEFORE cutting over
kubectl rollout status deploy/demo-green

# Surgically update spec.selector on demo-svc (JSON format: outer keys -> inner keys)
kubectl patch svc demo-svc \
  -p '{"spec":{"selector":{"app":"demo-bg","slot":"green"}}}'
```

---

### Mission 2: Cut Over `taskpulse-bg-svc` from Blue to Green

Remember, `setup.sh` already deployed **`taskpulse-blue`** (`taskpulse-api:1.0`, 2 replicas, labels `app=taskpulse-bg, slot=blue`) and **`taskpulse-bg-svc`** pointing at Blue. Here is what `verify.sh` checks for Mission 2:
- Deployment **`taskpulse-green`** in `ckad-m04` with **`2`** Ready replicas running **`taskpulse-api:2.0`** and Pod template labels **`app: taskpulse-bg`** and **`slot: green`**
- Service **`taskpulse-bg-svc`** selector set to **`app: taskpulse-bg`** AND **`slot: green`**, with **`2`** Ready endpoints

Follow these steps in order:

#### Step 1 — Inspect the Existing Blue Baseline

Read `starter/blue-baseline.yaml` so you can see the exact structure of `taskpulse-blue` and `taskpulse-bg-svc`:

```bash
cat starter/blue-baseline.yaml
```

Notice how `taskpulse-blue` uses `app: taskpulse-bg` and `slot: blue`, and `taskpulse-bg-svc` selects both labels.

#### Step 2 — Create `taskpulse-green.yaml`

Create a new file called `taskpulse-green.yaml` modeled directly on `taskpulse-blue`, switching `blue` → `green` and `1.0` → `2.0`:

```bash
cat <<'EOF' > taskpulse-green.yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: taskpulse-green
  namespace: ckad-m04
  labels:
    app: taskpulse-bg
    slot: green
spec:
  replicas: 2
  selector:
    matchLabels:
      app: taskpulse-bg
      slot: green
  template:
    metadata:
      labels:
        app: taskpulse-bg
        slot: green
    spec:
      containers:
        - name: api
          image: taskpulse-api:2.0
          imagePullPolicy: IfNotPresent
          ports:
            - containerPort: 8080
EOF
```

#### Step 3 — Deploy Green and Wait Until It Is 100% Ready

Apply `taskpulse-green.yaml` and wait for both Pods to pass startup **before** touching the Service:

```bash
kubectl apply -f taskpulse-green.yaml
kubectl -n ckad-m04 rollout status deploy/taskpulse-green
kubectl -n ckad-m04 get pods -l app=taskpulse-bg --show-labels
```

**Healthy checkpoint:** You should see **4** Running Pods total — 2 with `slot=blue` and 2 with `slot=green`. Right now, live traffic through `taskpulse-bg-svc` still goes 100% to `blue` (`v1.0`).

#### Step 4 — Flip the Service Selector to Green (Cutover!)

Run a one-line strategic merge patch to point `taskpulse-bg-svc` at `slot: green` while keeping `app: taskpulse-bg` (and leaving `taskpulse-blue` running for instant rollback):

```bash
kubectl -n ckad-m04 patch svc taskpulse-bg-svc \
  -p '{"spec":{"selector":{"app":"taskpulse-bg","slot":"green"}}}'
```

#### Watch What's Happening Under the Hood

Check the Service selector, confirm the `EndpointSlice` now holds the 2 `taskpulse-green` Pod IPs, and send a real HTTP request through `taskpulse-bg-svc`:

```bash
kubectl -n ckad-m04 get svc taskpulse-bg-svc -o wide
kubectl -n ckad-m04 get endpointslices -l kubernetes.io/service-name=taskpulse-bg-svc

kubectl -n ckad-m04 run tmp-bg --rm -i --restart=Never --image=taskpulse-api:1.0 --image-pull-policy=IfNotPresent -- \
  python3 -c "import urllib.request; print(urllib.request.urlopen('http://taskpulse-bg-svc/').read().decode())"
```

**Healthy checkpoint:** The JSON response immediately prints `"version": "2.0"`.

#### Your Turn (Small Tweak)

Experience how fast a Blue/Green emergency rollback is! Patch `taskpulse-bg-svc` back to `"slot":"blue"`, re-run the quick `tmp-bg` HTTP check to see `"version": "1.0"` return instantly, and then **patch it back to `"slot":"green"`** so `verify.sh` passes!

---

## Part 3: Canary Releases — One New Chef on a Five-Chef Line *(~40 min)*

> [!NOTE]
> **Vocabulary Box — New Terms in Part 3**
> - **Canary Deployment** — A cautious release strategy that routes only a small slice of live traffic (e.g., 20%) to the new version while keeping most users on the proven version so problems show up before a full launch.
> - **Replica Ratio** — Using the number of Pods in each Deployment (such as 4 stable Pods vs. 1 canary Pod) to control the traffic split when a shared `Service` spreads requests evenly across all matching Pods.
> - **`Endpoint` / `EndpointSlice`** — The live phonebook of Ready Pod IP addresses that a `Service` sends traffic to (`EndpointSlice` is the modern, scalable replacement for the older `Endpoints` object — covered in detail in Module 07).
> - **Immutable `matchLabels`** — The label filter (`spec.selector.matchLabels`) a Deployment uses to claim its Pods; once created, this field is **locked forever** and cannot be edited without recreating the Deployment.
>
> *Need a refresher on earlier terms? Check the [Plain-English Glossary](../../docs/glossary.md).*

### Why Canary Works Using Pure Labels & Replica Math

Blue/Green sends 100% of users to `v2.0` in a single blink. What if you want to be more cautious and expose only **20%** of live traffic to `v2.0` first to monitor error rates and latency in the real world?

Just like Blue/Green, native Kubernetes doesn't have a built-in `kind: Canary`. Instead, it exploits two simple facts about Services and Deployments:

1. **A `Service` load-balances evenly across EVERY Ready Pod matching its selector.** If a Service's `EndpointSlice` contains 5 Pod IPs — 4 running `v1.0` and 1 running `v2.0` — then each incoming request has a `4/5` (**80%**) chance of hitting `v1.0` and a `1/5` (**20%**) chance of hitting `v2.0`.
2. **Each Deployment needs its own private label so the two Deployments don't fight.** Think of it like placing **1 new chef (`v2.0`) onto a 5-chef kitchen line alongside 4 veterans (`v1.0`)**:
   - **Shared label (`app: taskpulse-canary`):** Worn by *all 5 chefs*. The front-door `Service` selects **ONLY** this label, so it sends orders to both kitchens!
   - **Private discriminator label (`track: stable` vs `track: canary`):** Included in each Deployment's `spec.selector.matchLabels` (which is **immutable** once created!) AND its Pod template labels, so `taskpulse-stable` manages *only* the 4 veterans and `taskpulse-canary` manages *only* the 1 newcomer.

```text
                  ┌──────────────────────────────┐
                  │ Service: taskpulse-canary-svc│
                  │ selector:                    │
                  │   app: taskpulse-canary      │  ◄── matches BOTH!
                  └──────────┬──────────┬────────┘
                     ~80%    │          │   ~20%
                             ▼          ▼
         ┌──────────────────────┐    ┌──────────────────────┐
         │ taskpulse-stable     │    │ taskpulse-canary     │
         │ v1.0 (4 replicas)    │    │ v2.0 (1 replica)     │
         │ app=taskpulse-canary │    │ app=taskpulse-canary │
         │ track=stable         │    │ track=canary         │
         └──────────────────────┘    └──────────────────────┘
```

Want to shift from 80/20 to 50/50? Just scale `stable` to `3` and `canary` to `3`. Ready to finish the launch? Scale `canary` up to `5` and `stable` down to `0`! *(One real-world caveat: native Service canaries are constrained by Pod counts — a 1% canary would require 99 stable + 1 canary Pods! For fine-grained percentage splits like 99%/1%, production teams use HTTP routers like Ingress annotations, Gateway API weights, or a service mesh — previewed in Module 08.)*

> **Before You Run It — Predict!**
> Notice each Deployment has a second label (`track: stable` vs `track: canary`).
> **What happens if you leave `track` out of the two Deployments' `spec.selector.matchLabels` so BOTH Deployments select only `app: taskpulse-canary`?**
> Pause and picture two ReplicaSets watching the exact same pool of Pods!

> **Exam Trap — Overlapping Deployment Selectors:**
> ```yaml
> # ❌ Broken: Both Deployments claim ANY Pod with app=taskpulse-canary —
> #    their ReplicaSets adopt each other's Pods and fight over scaling!
> spec:
>   selector:
>     matchLabels:
>       app: taskpulse-canary
>
> # ✅ Fixed: Each Deployment narrows its own matchLabels with track,
> #    while ONLY the shared Service drops track!
> spec:
>   selector:
>     matchLabels:
>       app: taskpulse-canary
>       track: canary   # (or track: stable)
> ```

---

### Worked Example (Read This First!): Annotated 3-Resource Canary YAML

Study how all three objects (`stable` Deployment, `canary` Deployment, and shared `Service`) fit cleanly into a single multi-document YAML file separated by `---` for a parallel demo app (`demo-canary`):

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: demo-stable
  namespace: default
spec:
  replicas: 4                     # <-- 4 out of 5 total Pods = ~80% traffic
  selector:
    matchLabels:
      app: demo-canary            # <-- Shared label (matched by Service)
      track: stable               # <-- Private label (keeps this Deployment isolated!)
  template:
    metadata:
      labels:
        app: demo-canary
        track: stable
    spec:
      containers:
        - name: web
          image: nginx:1.25       # <-- Proven stable version
          ports:
            - containerPort: 80
---                               # <-- YAML document separator (starts a 2nd Kubernetes object)
apiVersion: apps/v1
kind: Deployment
metadata:
  name: demo-canary
  namespace: default
spec:
  replicas: 1                     # <-- 1 out of 5 total Pods = ~20% traffic
  selector:
    matchLabels:
      app: demo-canary            # <-- Same shared label!
      track: canary               # <-- Different private label!
  template:
    metadata:
      labels:
        app: demo-canary
        track: canary
    spec:
      containers:
        - name: web
          image: nginx:1.26       # <-- New canary version under test
          ports:
            - containerPort: 80
---                               # <-- Starts the 3rd Kubernetes object (shared Service)
apiVersion: v1
kind: Service
metadata:
  name: demo-canary-svc
  namespace: default
spec:
  type: ClusterIP                 # <-- Internal cluster-only virtual IP
  selector:
    app: demo-canary              # <-- ONLY the shared label! Do NOT include 'track' here!
  ports:
    - name: http
      port: 80                    # <-- Port clients call (http://demo-canary-svc/)
      targetPort: 80              # <-- Port inside the container
```

---

### Mission 3: Launch an 80/20 Canary Split

Here is what `verify.sh` checks for Mission 3 in namespace **`ckad-m04`**:
- Deployment **`taskpulse-stable`**: **`4`** Ready replicas, **`taskpulse-api:1.0`**, labels `app: taskpulse-canary` + `track: stable`
- Deployment **`taskpulse-canary`**: **`1`** Ready replica, **`taskpulse-api:2.0`**, labels `app: taskpulse-canary` + `track: canary`
- Service **`taskpulse-canary-svc`**: selector **`app: taskpulse-canary`** ONLY (no `track`!), port **`80`** → `targetPort: 8080`, **`5`** total Ready endpoints

Follow these steps in order:

#### Step 1 — Copy and Inspect the Starter Outline

```bash
cp starter/canary-todo.yaml canary.yaml
cat canary.yaml
```

Notice `starter/canary-todo.yaml` already gives you the skeleton of `taskpulse-stable` with `# TODO` comments and reminds you to append `taskpulse-canary` and `taskpulse-canary-svc` after `---`.

#### Step 2 — Write All Three Resources into `canary.yaml`

Open `canary.yaml` and fill in the `TODO` lines for `taskpulse-stable`, then append `taskpulse-canary` and `taskpulse-canary-svc`. *(Watch out: never run `kubectl expose deploy/taskpulse-stable` blindly for a Canary Service, because `expose` copies **both** `app` and `track: stable` into the Service selector — starving your Canary of traffic!)*

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: taskpulse-stable
  namespace: ckad-m04
spec:
  replicas: 4                    # <-- 80% share (4 of 5 Pods)
  selector:
    matchLabels:
      app: taskpulse-canary
      track: stable              # <-- Isolates stable ReplicaSet from canary Pods
  template:
    metadata:
      labels:
        app: taskpulse-canary
        track: stable
    spec:
      containers:
        - name: api
          image: taskpulse-api:1.0
          imagePullPolicy: IfNotPresent
          ports:
            - containerPort: 8080
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: taskpulse-canary
  namespace: ckad-m04
spec:
  replicas: 1                    # <-- 20% share (1 of 5 Pods)
  selector:
    matchLabels:
      app: taskpulse-canary
      track: canary              # <-- Isolates canary ReplicaSet from stable Pods
  template:
    metadata:
      labels:
        app: taskpulse-canary
        track: canary
    spec:
      containers:
        - name: api
          image: taskpulse-api:2.0
          imagePullPolicy: IfNotPresent
          ports:
            - containerPort: 8080
---
apiVersion: v1
kind: Service
metadata:
  name: taskpulse-canary-svc
  namespace: ckad-m04
spec:
  type: ClusterIP
  selector:
    app: taskpulse-canary        # <-- ONLY app! Omitting track matches BOTH Deployments
  ports:
    - name: http
      port: 80                   # <-- Service port
      targetPort: 8080           # <-- Container port
```

#### Step 3 — Apply and Confirm All 5 Ready Endpoints

```bash
kubectl apply -f canary.yaml
kubectl -n ckad-m04 rollout status deploy/taskpulse-stable
kubectl -n ckad-m04 rollout status deploy/taskpulse-canary
kubectl -n ckad-m04 get endpointslices -l kubernetes.io/service-name=taskpulse-canary-svc
```

**Healthy checkpoint:** Under `ENDPOINTS`, you should see **5** IP addresses (4 from `taskpulse-stable` + 1 from `taskpulse-canary`).

#### Watch What's Happening Under the Hood

Fire 20 real HTTP requests through `taskpulse-canary-svc` and tally how many hit `1.0` vs `2.0`:

```bash
kubectl -n ckad-m04 run canary-test --rm -i --restart=Never --image=taskpulse-api:1.0 --image-pull-policy=IfNotPresent -- \
  python3 -c "
import urllib.request, json
from collections import Counter
c = Counter(json.loads(urllib.request.urlopen('http://taskpulse-canary-svc/').read())['version'] for _ in range(20))
print('Traffic distribution over 20 requests:', dict(c))
"
```

You should see roughly 15–17 hits on `1.0` and 3–5 hits on `2.0`!

#### Your Turn (Small Tweak)

Try shifting the Canary ratio to **50/50** (2 stable + 2 canary) with `kubectl scale`, re-run the 20-request tally above to watch the split even out, and then **scale back to `4` stable and `1` canary** before running `./verify.sh`:

```bash
kubectl -n ckad-m04 scale deploy/taskpulse-stable --replicas=2
kubectl -n ckad-m04 scale deploy/taskpulse-canary --replicas=2
# Re-run the 20-request canary-test above, then restore 4/1:
kubectl -n ckad-m04 scale deploy/taskpulse-stable --replicas=4
kubectl -n ckad-m04 scale deploy/taskpulse-canary --replicas=1
```

---

## CKAD Bonus Primitives: Auto-Scaling (`HPA`) & Safe Evictions (`PodDisruptionBudget`)

Deployments keep a fixed replica count healthy — but two closely related CKAD primitives make Deployments resilient under real traffic spikes and cluster maintenance (reference-only bonus here; not graded by `./verify.sh`):

> [!NOTE]
> **Vocabulary Box — Auto-Scaling & Disruption Guardrails**
> - **`HorizontalPodAutoscaler` (`HPA`, `autoscaling/v2`)** — A controller that watches live Pod metrics (like average CPU or memory utilization) and automatically adjusts a Deployment's `spec.replicas` between `minReplicas` and `maxReplicas`.
> - **`PodDisruptionBudget` (`PDB`, `policy/v1`, `minAvailable` / `maxUnavailable`)** — A safety floor limiting how many matching Pods may be evicted at the same time during **voluntary** disruptions (set **either** `minAvailable` **or** `maxUnavailable` — never both!).

### 1. Auto-Scaling Deployments with `HorizontalPodAutoscaler` (`HPA`)

Instead of manually running `kubectl scale` at 2 AM, an `HPA` periodically queries the cluster's **Metrics Server** and scales your Deployment up when load rises and back down when traffic subsides.

**Two mandatory prerequisites (classic CKAD exam gotcha!):**
1. **Metrics Server** must be running in the cluster so `kubectl top pods` works.
2. Every container in the target Deployment **must define `resources.requests.cpu`** (e.g., `cpu: 100m`). Without CPU `requests`, Kubernetes has no denominator to calculate `%` utilization — and `kubectl get hpa` stays stuck showing **`TARGETS: <unknown>/70%`**!

```bash
# Fastest CKAD imperative generator (add --dry-run=client -o yaml to inspect or tweak!)
kubectl autoscale deploy taskpulse-api --cpu-percent=70 --min=2 --max=6 --dry-run=client -o yaml
```

```yaml
apiVersion: autoscaling/v2          # Always use autoscaling/v2 (v1 is legacy!)
kind: HorizontalPodAutoscaler
metadata:
  name: taskpulse-api
  namespace: ckad-m04
spec:
  scaleTargetRef:                   # Which workload controller to scale
    apiVersion: apps/v1
    kind: Deployment
    name: taskpulse-api
  minReplicas: 2                    # Never scale below 2 Pods
  maxReplicas: 6                    # Never scale above 6 Pods
  metrics:
    - type: Resource
      resource:
        name: cpu
        target:
          type: Utilization
          averageUtilization: 70    # Scale up if average CPU > 70% of requests.cpu
```

### 2. Protecting Availability During Maintenance with `PodDisruptionBudget` (`PDB`)

A `PodDisruptionBudget` tells cluster administrators and maintenance tools: *"Never evict so many Pods of my app at once that we drop below our safety floor."*

- **What PDB protects against:** **Voluntary** disruptions that use the Kubernetes Eviction API — such as `kubectl drain <node>`, cluster node upgrades, and cluster autoscaler scale-down.
- **What PDB does NOT block:** **Involuntary** failures (node hardware crash, `OOMKilled`, kernel panic) or someone running a direct `kubectl delete pod`!

```bash
# Fastest CKAD imperative generator (use --min-available OR --max-unavailable, never both!)
kubectl create pdb taskpulse-pdb --selector=app=taskpulse --min-available=2 --dry-run=client -o yaml
```

```yaml
apiVersion: policy/v1               # Stable GA API version for PDBs
kind: PodDisruptionBudget
metadata:
  name: taskpulse-pdb
  namespace: ckad-m04
spec:
  minAvailable: 2                   # Keep at least 2 matching Pods healthy during drains
  # maxUnavailable: 1               # Alternative: allow at most 1 Pod down at a time (integer or %)
  selector:
    matchLabels:
      app: taskpulse                # Must match the target Pods' labels!
```

---

## Verify & Lock It In *(~10 min)*

Run the automated verifier to grade all three release strategies:

```bash
./verify.sh
```

Once every check passes, compare your manifests against [`solution/solution.md`](solution/solution.md).

### Teach It Back (Quick Active Recall)

Test yourself out loud before clicking to reveal — explaining it in your own words is what makes it stick:

<details>
<summary>1. Your teammate runs <code>kubectl scale deploy/taskpulse-api --replicas=6</code> and wonders why <code>kubectl rollout history</code> didn't add a new revision. How do you explain it?</summary>

Scaling only updates `.spec.replicas` on the active ReplicaSet. Kubernetes only hashes `.spec.template`, creates a new ReplicaSet, and increments the rollout revision when you modify something inside `.spec.template`.
</details>

<details>
<summary>2. A 4-replica Deployment uses <code>maxSurge: 1</code> and <code>maxUnavailable: 0</code>. You push an image that crashes immediately on boot. How many healthy old Pods stay serving traffic?</summary>

**All 4.** Because `maxUnavailable: 0` forbids dropping below `4 - 0 = 4` Ready Pods, Kubernetes spins up 1 surge Pod (5 total), waits indefinitely for it to turn Ready, and leaves every single healthy old Pod untouched.
</details>

<details>
<summary>3. Your 80/20 native Canary looks healthy and leadership wants a 50/50 split with 6 total Pods. What's the fastest way to shift traffic?</summary>

Scale `taskpulse-stable` to **3** replicas and `taskpulse-canary` to **3** replicas (`kubectl scale`). Because `taskpulse-canary-svc` load-balances equally across all 6 matching Ready endpoints, traffic immediately shifts to 50/50.
</details>

<details>
<summary>4. A legacy app holds an exclusive <code>ReadWriteOnce</code> volume lock so two versions can never run at the same time. Which Deployment strategy do you choose, and what YAML mistake must you avoid?</summary>

Set `spec.strategy.type: Recreate` (which terminates all old Pods before creating new ones), and make sure you **remove** any `spec.strategy.rollingUpdate:` block — otherwise the API server rejects the manifest.
</details>

---

**Next up → [Module 05: Observability, Health Probes & Debugging](../05-observability-and-debug/README.md):** Zero-downtime rollouts only truly protect users when Kubernetes knows whether your app is *still warming up*, *temporarily busy*, or *completely frozen* — next, we wire up real health probes and rescue four broken production Pods.
