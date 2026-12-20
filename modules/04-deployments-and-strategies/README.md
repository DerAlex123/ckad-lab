# Module 04 — Deployments & Release Strategies

> Namespace: `ckad-m04` · Time: ~2–3h · CKAD: Application Deployment (20%) · Reference: [Plain-English Glossary](../../docs/glossary.md)

## The Problem Today

In **Module 03**, you mastered multi-container Pods, init containers, Jobs, CronJobs, and DaemonSets. TaskPulse's supporting jobs are humming — and now **`taskpulse-api:2.0`** is finally ready to ship.

There's just one catch: if you run bare Pods, upgrading means deleting the old Pod and leaving users staring at connection errors while the new one boots. Even worse, what if `2.0` has a broken image tag or a surprise bug? You can't afford a 3 AM outage. Today you'll put TaskPulse under real **Deployment** control and practice the three release strategies every Kubernetes engineer (and CKAD candidate) needs in muscle memory: **Rolling Updates**, **Blue/Green**, and **Canary**.

### Spin Up Your Lab First

Run `setup.sh` to create namespace `ckad-m04` and seed the baseline Blue environment you'll need in Part 2 (in `kubectl`, `deploy` = Deployments, `rs` = ReplicaSets, and `svc` = Services):

```bash
cd ~/ckad-lab/modules/04-deployments-and-strategies
./setup.sh
kubectl -n ckad-m04 get deploy,rs,pods,svc --show-labels
```

You should see `taskpulse-blue` (2 Pods) and `taskpulse-bg-svc` waiting quietly in the background. Let's leave them alone until Part 2 and start with rolling updates.

---

## Part 1: Rolling Updates & Your Instant Undo Button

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

Think of a **Deployment** as a **shift manager** swapping the morning crew (`ReplicaSet v1`) for the afternoon crew (`ReplicaSet v2`) without ever locking the front doors.

A bare `Pod` dies forever when its node fails. A `ReplicaSet` keeps *N* identical Pods alive, but it doesn't know how to upgrade them safely. A `Deployment` sits one level above and orchestrates smooth handoffs *between* ReplicaSets:

```mermaid
flowchart TD
    D["Deployment: taskpulse-api<br/>(desired: 3 replicas, v2.0)"]
    RS1["ReplicaSet: ...-6f8b9c<br/>(v1.0 — scaled to 0, kept for rollback)"]
    RS2["ReplicaSet: ...-7c4d2a<br/>(v2.0 — scaled to 3, serving traffic)"]
    P1["Pod (v2.0)"]
    P2["Pod (v2.0)"]
    P3["Pod (v2.0)"]

    D -->|manages| RS1
    D -->|manages| RS2
    RS2 -->|owns| P1
    RS2 -->|owns| P2
    RS2 -->|owns| P3
```

Every time you edit anything inside `.spec.template` (an image, env var, or label), the Deployment controller hashes the template and spins up a **brand-new `ReplicaSet`**. Old ReplicaSets aren't thrown away — they stay parked at `0` replicas (up to `spec.revisionHistoryLimit`, default `10`) so `kubectl rollout undo` can scale an older crew right back up in seconds. *(Scaling `.spec.replicas` alone does **not** create a new ReplicaSet or bump the revision.)*

### Controlling the Swap: `maxSurge` & `maxUnavailable`

By default, a Deployment uses **`strategy.type: RollingUpdate`** (the alternative, **`Recreate`**, kills *all* old Pods first before starting any new ones — useful only when two versions literally cannot coexist, like an exclusive `ReadWriteOnce` disk lock).

Two knobs decide how aggressively `RollingUpdate` swaps Pods (accepting integers like `1` or percentages like the default `25%`):
- **`maxSurge`**: How many *extra* Pods above `replicas` can exist temporarily during a rollout.
- **`maxUnavailable`**: How many Pods are allowed to be offline during the swap.

Watch what happens with `replicas: 3`, `maxSurge: 1`, and `maxUnavailable: 0`:

```text
Max total Pods allowed  = 3 + 1 = 4
Min Ready Pods required = 3 - 0 = 3

Step 0: [v1] [v1] [v1]                 (3 v1)
Step 1: [v1] [v1] [v1] [v2-booting]    (surge +1 -> wait until v2 is Ready!)
Step 2: [v1] [v1]      [v2] [v2-boot]  (only now kill 1 v1, surge next v2)
Step 3: [v1]           [v2] [v2] [v2-b]
Step 4:                [v2] [v2] [v2]  (done — zero capacity dip!)
```

> **Exam Trap — Incompatible Strategy Fields:**
> ```yaml
> # ❌ Broken: Kubernetes rejects rollingUpdate settings under Recreate
> #    (and also rejects maxSurge: 0 + maxUnavailable: 0!)
> strategy:
>   type: Recreate
>   rollingUpdate:
>     maxSurge: 1
>
> # ✅ Fixed: Recreate stands alone; RollingUpdate owns surge/unavailable
> strategy:
>   type: RollingUpdate
>   rollingUpdate:
>     maxSurge: 1
>     maxUnavailable: 0
> ```

> **Before You Run It — Predict!**
> With `replicas: 3`, `maxSurge: 1`, and `maxUnavailable: 0`, suppose you accidentally roll out a nonexistent image tag `taskpulse-api:9.9`.
> **Will TaskPulse users see downtime? How many healthy `2.0` Pods remain running?**
> Lock in your answer — you're about to test it live in Mission 1.

### Mission 1: Zero-Downtime Rolling Update & Rollback Drill

Build this in namespace **`ckad-m04`** without copy-pasting a finished solution (use `--dry-run=client -o yaml`, `kubectl explain`, or inspect `starter/taskpulse-api-todo.yaml` as a checklist):

1. Create Deployment **`taskpulse-api`**:
   - **`3`** replicas
   - Container name: **`api`** *(exact name matters for `set image` and verification!)*
   - Image: **`taskpulse-api:1.0`** with `imagePullPolicy: IfNotPresent`
   - Container port: **`8080`**
   - Strategy: **`RollingUpdate`** with **`maxSurge: 1`** and **`maxUnavailable: 0`**
2. Wait until all 3 `1.0` Pods are Ready.
3. Roll forward container `api` from `taskpulse-api:1.0` to **`taskpulse-api:2.0`** and watch the rollout finish (this bumps the revision to `>= 2`).
4. **Intentional Break & Rollback Drill:**
   - Push the broken tag **`taskpulse-api:9.9`** onto container `api`.
   - Pause and check `get rs,pods -l app=taskpulse-api` to verify your prediction!
   - Run **`kubectl rollout undo`** to roll cleanly back to **`taskpulse-api:2.0`**, and confirm all 3 replicas are Ready on `2.0`.

<details>
<summary>Stuck? Open a nudge — Generating the manifest & checking strategy fields</summary>

Start from an imperative skeleton instead of typing YAML from scratch:
```bash
kubectl -n ckad-m04 create deployment taskpulse-api \
  --image=taskpulse-api:1.0 --replicas=3 --port=8080 \
  --dry-run=client -o yaml > taskpulse-api.yaml
```
Check the exact strategy field names:
```bash
kubectl explain deployment.spec.strategy.rollingUpdate
```
In `taskpulse-api.yaml`: rename the container to `api`, add `imagePullPolicy: IfNotPresent`, and add `strategy.type: RollingUpdate` with `maxSurge: 1` and `maxUnavailable: 0`. Then `kubectl apply -f taskpulse-api.yaml`.
</details>

<details>
<summary>Stuck? Open a nudge — Rolling forward, breaking, and undoing</summary>

```bash
kubectl -n ckad-m04 rollout status deploy/taskpulse-api
kubectl -n ckad-m04 set image deploy/taskpulse-api api=taskpulse-api:2.0
kubectl -n ckad-m04 rollout status deploy/taskpulse-api
kubectl -n ckad-m04 rollout history deploy/taskpulse-api

# Intentional break — watch what maxUnavailable: 0 does!
kubectl -n ckad-m04 set image deploy/taskpulse-api api=taskpulse-api:9.9
kubectl -n ckad-m04 get rs,pods -l app=taskpulse-api

# Roll back cleanly to 2.0:
kubectl -n ckad-m04 rollout undo deploy/taskpulse-api
kubectl -n ckad-m04 rollout status deploy/taskpulse-api
```
*(Tip: `CHANGE-CAUSE` shows `<none>` by default since `--record` was removed; on the exam, annotate with `kubernetes.io/change-cause="..."` if asked to record a reason.)*
</details>

#### Watch What's Happening Under the Hood

```bash
kubectl -n ckad-m04 get deploy,rs -l app=taskpulse-api
kubectl -n ckad-m04 rollout history deploy/taskpulse-api
kubectl -n ckad-m04 describe deploy taskpulse-api | grep -E "StrategyType|RollingUpdateStrategy|Image:"
```

> **Wait — why does that happen?**
> 1. **Zero downtime during the `9.9` break:** Because `maxUnavailable: 0` forbids dropping below 3 healthy Pods, Kubernetes created 1 surge Pod for `9.9`, watched it stall in `ErrImagePull`/`ImagePullBackOff` *(the status Kubernetes shows when an image tag can't be pulled — explored deeply in Module 05)*, and refused to kill *any* of your 3 working `2.0` Pods!
> 2. **Why did `rollout undo` bump the revision number *up* instead of down?** Kubernetes never rewrites history. Rolling back copies the older ReplicaSet's Pod template and promotes that ReplicaSet to the *newest* revision number (e.g., revision 4), while scaling the broken `9.9` ReplicaSet down to `0`.

---

## Part 2: Blue/Green Releases — Flipping the Doorway Sign

> [!NOTE]
> **Vocabulary Box — New Terms in Part 2**
> - **Blue/Green Deployment** — A release strategy where you run two complete, parallel environments (`blue` = current live version, `green` = new version) side by side and switch 100% of traffic over in one instant flip.
> - **Service Selector Swap** — Editing the `spec.selector` labels on a Kubernetes `Service` (the stable front-door address) so it stops pointing at `blue` Pods and points at `green` Pods instead.
> - **Cutover** — The exact moment live traffic switches from the old version (`blue`) to the new version (`green`).
> - **Strategic Merge Patch (`kubectl patch`)** — A one-line command that surgically updates just a few specified fields on a live Kubernetes object without replacing the entire manifest.
> - **`EndpointSlice` & `kube-proxy`** *(preview of Module 07)* — An `EndpointSlice` is the live list of Ready Pod IP addresses behind a `Service`; `kube-proxy` is the networking agent on every node that turns that list into real traffic-routing rules.

Rolling updates mix `v1.0` and `v2.0` traffic briefly while Pods swap over. What if you want an **instant, all-at-once cutover** — and an equally instant rollback?

Picture running **two identical restaurant kitchens** side by side:
- **`blue`** (`v1.0`) is serving every customer right now.
- **`green`** (`v2.0`) boots up quietly next door so you can smoke-test it with zero live traffic.

Customers enter through one front door (`Service: taskpulse-bg-svc`). When `green` is proven healthy, you don't remodel `blue` — you just **flip the doorway sign** (`spec.selector`) from `slot: blue` to `slot: green`. If anything smells wrong a minute later, flip the sign back to `blue`. *(The trade-off: you temporarily pay for 2× the Pods while both kitchens stay warm.)*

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

### Mission 2: Cut Over `taskpulse-bg-svc` from Blue to Green

Remember, `setup.sh` already deployed **`taskpulse-blue`** (`taskpulse-api:1.0`, 2 replicas, labels `app=taskpulse-bg,slot=blue`) and **`taskpulse-bg-svc`** pointing at Blue. You can inspect `starter/blue-baseline.yaml` to see how Blue is built.

In namespace **`ckad-m04`**:
1. Create Deployment **`taskpulse-green`**:
   - **`2`** replicas
   - Image: **`taskpulse-api:2.0`** (`imagePullPolicy: IfNotPresent`), container port **`8080`**
   - Pod template labels (and matching Deployment `spec.selector.matchLabels`): **`app: taskpulse-bg`** and **`slot: green`**
2. Wait until both `taskpulse-green` Pods are `Ready` (`kubectl -n ckad-m04 rollout status deploy/taskpulse-green`).
3. Update Service **`taskpulse-bg-svc`** so its selector routes to **`app: taskpulse-bg`** and **`slot: green`**. Leave `taskpulse-blue` running so instant rollback stays available.

<details>
<summary>Stuck? Open a nudge — Building Green & flipping the Service selector</summary>

Inspect the live Blue Deployment to mirror its structure:
```bash
kubectl -n ckad-m04 get deploy taskpulse-blue -o yaml
```
Once `taskpulse-green` is `2/2 Ready`, flip the Service selector with `kubectl edit svc` or a one-line patch:
```bash
kubectl -n ckad-m04 patch svc taskpulse-bg-svc \
  -p '{"spec":{"selector":{"app":"taskpulse-bg","slot":"green"}}}'
```
</details>

#### Watch What's Happening Under the Hood

Check the Service selector, watch the EndpointSlice IPs match `taskpulse-green`, and send a real HTTP request through the Service:

```bash
kubectl -n ckad-m04 get svc taskpulse-bg-svc -o wide
kubectl -n ckad-m04 get endpointslices -l kubernetes.io/service-name=taskpulse-bg-svc

kubectl -n ckad-m04 run tmp-bg --rm -i --restart=Never --image=taskpulse-api:1.0 --image-pull-policy=IfNotPresent -- \
  python3 -c "import urllib.request; print(urllib.request.urlopen('http://taskpulse-bg-svc/').read().decode())"
```

You should immediately see `"version": "2.0"`. Behind the scenes, the **EndpointSlice controller** noticed the new selector, swapped the backing Pod IPs, and `kube-proxy` updated routing rules across the cluster within milliseconds.

---

## Part 3: Canary Releases — One New Chef on a Five-Chef Line

> [!NOTE]
> **Vocabulary Box — New Terms in Part 3**
> - **Canary Deployment** — A cautious release strategy that routes only a small slice of live traffic (e.g., 20%) to the new version while keeping most users on the proven version so problems show up before a full launch.
> - **Replica Ratio** — Using the number of Pods in each Deployment (such as 4 stable Pods vs. 1 canary Pod) to control the traffic split when a shared `Service` spreads requests evenly across all matching Pods.
> - **`Endpoint` / `EndpointSlice`** — The live phonebook of Ready Pod IP addresses that a `Service` sends traffic to (`EndpointSlice` is the modern, scalable replacement for the older `Endpoints` object — covered in detail in Module 07).
> - **Immutable `matchLabels`** — The label filter (`spec.selector.matchLabels`) a Deployment uses to claim its Pods; once created, this field is **locked forever** and cannot be edited without recreating the Deployment.

Blue/Green sends 100% of users to `v2.0` in a single blink. What if you only want to expose **20%** of traffic to `v2.0` first to see how it behaves in the wild?

Think of a **Canary** release like placing **1 new chef (`v2.0`) onto a 5-chef kitchen line alongside 4 veterans (`v1.0`)**. A Kubernetes `Service` distributes incoming requests evenly across every Ready Pod matching its selector. Give both Deployments a **shared label** (`app: taskpulse-canary`), let the Service select *only* that shared label, and your replica ratio becomes your traffic split: **4 stable + 1 canary = ~80% / ~20%**.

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

### Mission 3: Launch an 80/20 Canary Split

Check `starter/canary-todo.yaml` if you want a guided outline, then create all three resources in namespace **`ckad-m04`**:

1. Deployment **`taskpulse-stable`**:
   - **`4`** replicas
   - Image: **`taskpulse-api:1.0`** (`imagePullPolicy: IfNotPresent`), container port **`8080`**
   - Pod labels AND Deployment selector: **`app: taskpulse-canary`** and **`track: stable`**
2. Deployment **`taskpulse-canary`**:
   - **`1`** replica
   - Image: **`taskpulse-api:2.0`** (`imagePullPolicy: IfNotPresent`), container port **`8080`**
   - Pod labels AND Deployment selector: **`app: taskpulse-canary`** and **`track: canary`**
3. Service **`taskpulse-canary-svc`**:
   - Selector: **`app: taskpulse-canary`** *(ONLY `app` — do NOT include `track`!)*
   - Port **`80`** → `targetPort: 8080`

<details>
<summary>Stuck? Open a nudge — Creating the shared Service without accidentally filtering by track</summary>

Watch out: `kubectl expose deploy/taskpulse-stable` copies *both* `app` and `track` into the Service selector! Either strip `track: stable` afterward, or generate the internal cluster-only Service (`ClusterIP`) cleanly with:
```bash
kubectl -n ckad-m04 create svc clusterip taskpulse-canary-svc --tcp=80:8080 --dry-run=client -o yaml
```
Then set `spec.selector` to `app: taskpulse-canary` before applying.
</details>

#### Watch What's Happening Under the Hood

First confirm the Service sees all **5** Ready endpoints, then fire 20 real HTTP requests through `taskpulse-canary-svc` and tally the versions:

```bash
kubectl -n ckad-m04 get endpointslices -l kubernetes.io/service-name=taskpulse-canary-svc

kubectl -n ckad-m04 run canary-test --rm -i --restart=Never --image=taskpulse-api:1.0 --image-pull-policy=IfNotPresent -- \
  python3 -c "
import urllib.request, json
from collections import Counter
c = Counter(json.loads(urllib.request.urlopen('http://taskpulse-canary-svc/').read())['version'] for _ in range(20))
print('Traffic distribution over 20 requests:', dict(c))
"
```

You should see roughly 15–17 hits on `1.0` and 3–5 hits on `2.0`. *(One real-world caveat to remember: native Service canaries are limited by replica math — a 1% canary would require 99 stable + 1 canary Pods! For fine-grained percentage splits, teams layer HTTP routers like Ingress annotations, Gateway API weights, or a service mesh on top — previewed in Module 08.)*

---

## Verify & Lock It In

Run the automated verifier to grade all three release strategies:

```bash
./verify.sh
```

Once every check passes, compare your manifests against [`solution/solution.md`](solution/solution.md).

### Teach It Back (Quick Active Recall)

Test yourself out loud before clicking to reveal — explaining it in your own words is what makes it stick:

<details>
<summary>1. Your teammate runs <code>kubectl scale deploy/taskpulse-api --replicas=6</code> and wonders why <code>kubectl rollout history</code> didn't add a new revision. How do you explain it?</summary>

Scaling only updates `.spec.replicas` on the active ReplicaSet. Kubernetes only creates a new ReplicaSet and increments the rollout revision when you modify `.spec.template`.
</details>

<details>
<summary>2. A 4-replica Deployment uses <code>maxSurge: 1</code> and <code>maxUnavailable: 0</code>. You push an image that crashes immediately on boot. How many healthy old Pods stay serving traffic?</summary>

**All 4.** Because `maxUnavailable: 0` forbids dropping below 4 Ready Pods, Kubernetes spins up 1 surge Pod (5 total), waits indefinitely for it to turn Ready, and leaves every single healthy old Pod untouched.
</details>

<details>
<summary>3. Your 80/20 native Canary looks healthy and leadership wants a 50/50 split with roughly 6 total Pods. What's the fastest way to shift traffic?</summary>

Scale `taskpulse-stable` to **3** replicas and `taskpulse-canary` to **3** replicas (`kubectl scale`). Because `taskpulse-canary-svc` load-balances equally across all 6 matching Ready endpoints, traffic immediately shifts to 50/50.
</details>

<details>
<summary>4. A legacy app holds an exclusive <code>ReadWriteOnce</code> volume lock so two versions can never run at the same time. Which Deployment strategy do you choose, and what YAML mistake must you avoid?</summary>

Set `spec.strategy.type: Recreate` (which terminates all old Pods before creating new ones), and make sure you **remove** any `spec.strategy.rollingUpdate:` block — otherwise the API server rejects the manifest.
</details>

---

**Next up → [Module 05: Observability, Health Probes & Debugging](../05-observability-and-debug/README.md):** Zero-downtime rollouts only truly protect users when Kubernetes knows whether your app is *still warming up*, *temporarily busy*, or *completely frozen* — next, we wire up real health probes and rescue four broken production Pods.
