# Module 09 — Application Packaging with Helm & Kustomize

> *CKAD Focus: Application Deployment (20% of the exam) — Helm package lifecycle & Kustomize template-free overlays.*
> *Need a refresher on an earlier term? Check the [Plain-English Glossary](../../docs/glossary.md).*

---

## The Problem Today

In Module 08, you gave TaskPulse a clean Traefik front door and zero-trust Calico firewalls—all written by hand for one single namespace. Now leadership asks: *"Great! Ship TaskPulse to `dev` (1 replica, v1.0), `staging` (versioned releases we can roll back in one command), and `prod` (3 replicas, v2.0)—by Friday."*

If you copy-paste your YAML files into three folders, someone *will* update a probe in `dev` and forget `prod`. Kubernetes solves multi-environment delivery with two exam-tested tools that think very differently:

- **Helm** is an **installer package manager** (like `apt` or `brew` for Kubernetes). You bundle Go templates + a `values.yaml` settings sheet into a **Chart**, and Helm tracks every install and upgrade as a numbered **Release** you can roll back in one command.
- **Kustomize** is a stack of **transparent acetate sheets / sticky notes** laid on top of plain, untouched Kubernetes YAML (`base/` + `overlays/dev` & `overlays/prod`). Zero templating syntax—and it's built straight into `kubectl apply -k`.

### First: Set the Stage

Reset the three target namespaces (`ckad-m09-helm`, `ckad-m09-dev`, and `ckad-m09-prod`) and peek at the local starter chart and Kustomize tree:

```bash
cd ~/ckad-lab/modules/09-helm-and-kustomize
./setup.sh

find starter -maxdepth 4 -type f | sort
cat starter/taskpulse-chart/values.yaml
```

Everything in `starter/` is 100% local and offline—no external repos needed!

---

## Part 1: Installing a Package With a Settings Sheet (Helm Install)

> [!NOTE]
> **Vocabulary Box — New Terms Here**
> - **Helm** — A Kubernetes package manager (like `apt` or `brew`) that bundles multi-resource apps so you can install, configure, upgrade, and roll them back as one unit.
> - **Chart** — A Helm package directory containing reusable YAML templates, metadata (`Chart.yaml`), and default settings (`values.yaml`).
> - **Go Template (`{{ .Values... }}`)** — Placeholder syntax inside a Chart's `templates/` files that Helm fills in with your chosen settings before sending plain YAML to Kubernetes.
> - **`values.yaml`** — A Chart's default settings sheet (replica count, image tag, env vars) that you can override per environment without touching the templates.
> - **Release** — One live, named installation of a Chart inside a specific namespace (tracked as a Kubernetes `Secret` receipt).
> - **`--set` vs. `--set-string` vs. `-f`** — Ways to override `values.yaml`: `--set` overrides one key on the CLI, `--set-string` forces a string (preventing YAML from turning `"1.0"` into the number `1`), and `-f file.yaml` loads overrides from a YAML file (priority: `--set` > `-f` > `values.yaml`).

When you run `helm install`, there's no hidden server process inside the cluster (Helm v3 removed the old in-cluster Tiller server years ago). Your local `helm` CLI grabs the Chart's `templates/`, merges your overrides on top of `values.yaml` (priority: `--set` > `-f file.yaml` > chart `values.yaml`), applies the rendered YAML to the API server, and saves a receipt—**Revision 1**—as a Kubernetes `Secret` inside that same namespace.

```mermaid
flowchart LR
    Chart["Local Chart<br/>starter/taskpulse-chart/"] --> CLI["Helm v3 CLI<br/>Template Engine"]
    Values["Your Settings<br/>(-f values.yaml / --set)"] --> CLI
    CLI -->|"Rendered YAML"| API["Kubernetes API Server<br/>(Deploy + Service + ConfigMap)"]
    CLI -->|"Saves Receipt"| Secret["Release Secret (v1)<br/>sh.helm.release.v1.taskpulse.v1"]
```

> **Exam Trap — Watch out for YAML float coercion on `"1.0"` and `"2.0"`!**
> ```bash
> ❌ Broken:  --set image.tag=1.0          # YAML can parse 1.0 as float 1 -> taskpulse-api:1 (ImagePullBackOff!)
> ✅ Fixed:   --set-string image.tag=1.0   # Forces a string -> taskpulse-api:1.0
> ✅ Best:    -f my-values.yaml            # With tag: "1.0" quoted in YAML!
> ```
> Whenever you want to verify what Helm is *about* to send without touching the cluster, run **`helm template`** first—it's your X-ray goggles.

### Mission 1 — Install TaskPulse v1 via Helm (`ckad-m09-helm`)

Deploy the local chart `./starter/taskpulse-chart` into namespace `ckad-m09-helm`:

- **Namespace:** `ckad-m09-helm`
- **Release name:** `taskpulse`
- **Chart path:** `./starter/taskpulse-chart`
- **Custom values:**
  - `replicaCount`: `2`
  - `image.tag`: `"1.0"` (string!)
  - `config.appEnv`: `"helm-staging"`

<details>
<summary>Stuck? Open a nudge</summary>

1. X-ray the rendered YAML first with `helm template`:
   ```bash
   helm template taskpulse ./starter/taskpulse-chart \
     -n ckad-m09-helm \
     --set replicaCount=2 \
     --set-string image.tag=1.0 \
     --set config.appEnv=helm-staging
   ```
   Confirm the rendered image is `taskpulse-api:1.0` (not `:1`!).
2. Then run `helm install taskpulse ./starter/taskpulse-chart -n ckad-m09-helm ... --wait` (using those flags or a clean `-f values-v1.yaml` file).

</details>

### Watch What's Happening Under the Hood

Look at your release, notice the `sh.helm.release.v1.taskpulse.v1` Secret sitting right in `ckad-m09-helm`, and query a live Pod:

```bash
helm list -n ckad-m09-helm
kubectl -n ckad-m09-helm get deploy,pods,cm,svc,secrets

POD=$(kubectl -n ckad-m09-helm get pod -l app.kubernetes.io/instance=taskpulse -o jsonpath='{.items[0].metadata.name}')
kubectl -n ckad-m09-helm exec "$POD" -- python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/').read().decode())"
```

*(Quick exam tip: `helm list` only checks your current namespace! If you ever can't find a release on the exam, run `helm list -A`.)*

---

## Part 2: Upgrades, Value Amnesia & Time-Travel Rollbacks

> [!NOTE]
> **Vocabulary Box — New Terms Here**
> - **Release Revision** — An ever-increasing version number (`1`, `2`, `3`...) stamped onto each install, upgrade, or rollback of a Helm release so you keep a full audit trail.
> - **`helm upgrade`** — Re-renders a Chart with new settings or templates, diffs every resource against the cluster, and creates the next Release Revision.
> - **`--reuse-values` vs. `--reset-values`** — Flags controlling how `helm upgrade` treats prior overrides: `--reuse-values` merges your new flags onto the previous revision's overrides, while `--reset-values` (the default behavior when omitted) drops prior overrides and starts clean from the Chart's `values.yaml`.
> - **`helm history`** — Displays the timeline of every revision for a release, including its status (`deployed` or `superseded`) and description.
> - **`helm rollback`** — Restores an earlier revision's exact manifests by creating a *brand-new* revision number (for example, rolling back from Rev `2` to Rev `1` creates Rev `3`).
> - **`helm template` / `helm lint`** — Offline safety checks: `helm template` prints the rendered YAML locally without touching the cluster, and `helm lint` checks your Chart for syntax or structural mistakes.

Upgrading a Helm release isn't just changing a Deployment image—Helm diffs **every** rendered resource (ConfigMaps, Services, Deployments) and stamps a brand-new numbered receipt in the namespace.

### Before You Run It — Predict!

Two quick mental checks before you run `helm upgrade`:

1. Suppose you upgrade `taskpulse` by running `helm upgrade taskpulse ./starter/taskpulse-chart -n ckad-m09-helm --set replicaCount=3 --set-string image.tag=2.0`—**without** passing `config.appEnv` or `--reuse-values`. **Predict:** What will `APP_ENV` become inside the new Pods?
2. After upgrading to Revision `2`, suppose you test rolling back with `helm rollback taskpulse 1`. **Predict:** Does `helm history` go back down to Revision `1`, or does it create Revision **`3`**?

> **Wait—why does `helm upgrade` suffer from "value amnesia"?**
> By default, `helm upgrade` starts fresh from the chart's built-in `values.yaml` and *only* applies the flags/files you hand it right now—so any old `--set` override like `config.appEnv=helm-staging` silently reverts to `"default"`!
>
> ```bash
> ❌ Broken:  helm upgrade taskpulse ./starter/taskpulse-chart --set replicaCount=3 --set-string image.tag=2.0
>             # Silently resets config.appEnv back to "default"!
>
> ✅ Fixed:   Pass --reuse-values with your new --set flags, OR (best practice!) pass a complete -f values-v2.yaml
> ```
> And Helm revisions **never go backward**—`helm rollback taskpulse 1` copies Revision 1's state forward into **Revision 3**, keeping a full audit trail!

### Mission 2 — Upgrade to v2 & Practice Rollback (`ckad-m09-helm`)

Upgrade your existing `taskpulse` release in `ckad-m09-helm` from `./starter/taskpulse-chart`:

- **Target values:**
  - `replicaCount`: `3`
  - `image.tag`: `"2.0"` (string!)
  - **Preserve** `config.appEnv`: `"helm-staging"`
- **Rollback drill (optional but awesome muscle memory):** Try `helm rollback taskpulse 1 -n ckad-m09-helm --wait`, inspect `helm history`, and then roll back to v2 (`helm rollback taskpulse 2 -n ckad-m09-helm --wait`).
- **Required final state:**
  - Release `taskpulse` in `ckad-m09-helm`: status `deployed`, revision `>= 2`
  - Deployment `taskpulse-api`: `3` Ready replicas running `taskpulse-api:2.0` reporting `"version": "2.0"` and `"environment": "helm-staging"`.

<details>
<summary>Stuck? Open a nudge</summary>

Either pass `--reuse-values` alongside `--set replicaCount=3 --set-string image.tag=2.0`, or write a tiny `values-v2.yaml` containing all three overrides (`replicaCount: 3`, `image.tag: "2.0"`, `config.appEnv: "helm-staging"`) and run:

```bash
helm upgrade taskpulse ./starter/taskpulse-chart -n ckad-m09-helm -f values-v2.yaml --wait
```

</details>

### Watch What's Happening Under the Hood

Check the full revision timeline, stored values, and live upgraded Pods:

```bash
helm history taskpulse -n ckad-m09-helm
helm get values taskpulse -n ckad-m09-helm
kubectl -n ckad-m09-helm get deploy taskpulse-api -o wide
```

---

## Part 3: Transparent Acetate Layers (Kustomize `base/` + `overlays/`)

> [!NOTE]
> **Vocabulary Box — New Terms Here**
> - **Kustomize** — A template-free Kubernetes configuration tool built directly into `kubectl` that customizes plain YAML for multiple environments by layering patches.
> - **`base/` vs. `overlays/`** — Folder convention where `base/` holds clean, shared YAML and `overlays/` (like `dev/`, `prod/`) holds small environment-specific tweaks on top without modifying `base/`.
> - **`kustomization.yaml`** — The control file inside each `base/` or `overlays/` folder listing which `resources` to include and which transformations to apply.
> - **`namePrefix`** — A Kustomize transformer that prepends a string (such as `dev-` or `prod-`) to every generated resource's name so environments never collide.
> - **`images` override** — A `kustomization.yaml` field that swaps an image's name or tag (such as `newTag: "2.0"`) across every manifest referencing it.
> - **`replicas` override** — A `kustomization.yaml` field that sets a Deployment's replica count—always targeting the **original `base/` name** (`taskpulse-api`), *before* `namePrefix` is added.
> - **`configMapGenerator` (and Content Hash Suffix)** — Builds a ConfigMap from literals or files and appends a short content hash to its name (updating Deployment `configMapRef` fields automatically) so config edits trigger a rolling Pod restart.
> - **`behavior: merge`** — Tells an overlay's `configMapGenerator` to merge its keys into an existing `base/` ConfigMap instead of failing with a duplicate-name error.
> - **Strategic Merge Patch** — A partial YAML snippet (under `patches:`) that Kustomize merges into a matching base resource using Kubernetes's built-in schema knowledge (for example, matching containers by `name`).
> - **`kubectl kustomize` vs. `kubectl apply -k`** — `kubectl kustomize <dir>` renders and prints the final YAML locally (preview only), while `kubectl apply -k <dir>` renders *and* applies it to your cluster.

Helm is unbeatable for packaging reusable software, but Go templates (`{{ .Values... }}`) can turn simple YAML into bracket soup. **Kustomize** takes the opposite philosophy: keep **100% valid, plain Kubernetes YAML** in a `base/` folder, then place transparent **overlay sheets** (`overlays/dev/`, `overlays/prod/`) on top that tweak just what differs per environment.

```text
starter/kustomize/
├── base/
│   ├── kustomization.yaml   # Clean baseline + configMapGenerator (APP_ENV=base)
│   ├── deployment.yaml      # Plain valid Deployment: taskpulse-api (1 replica, tag 1.0)
│   └── service.yaml         # Plain valid Service: taskpulse-svc
└── overlays/
    ├── dev/
    │   └── kustomization.yaml   # Acetate #1: ckad-m09-dev, prefix dev-, 1 replica, 1.0, APP_ENV=dev
    └── prod/
        └── kustomization.yaml   # Acetate #2: ckad-m09-prod, prefix prod-, 3 replicas, 2.0, APP_ENV=prod
```

Inspect the starter base and overlay skeletons before touching them:

```bash
cat starter/kustomize/base/kustomization.yaml
cat starter/kustomize/overlays/dev/kustomization.yaml
cat starter/kustomize/overlays/prod/kustomization.yaml
```

### Before You Run It — Predict!

Look at `starter/kustomize/base/kustomization.yaml`—it uses `configMapGenerator` to build `taskpulse-config`.

**Pause and predict:**
1. When you render an overlay with `kubectl kustomize`, Kustomize appends a weird random suffix like `prod-taskpulse-config-8f9k2m7b4c` to the ConfigMap name *and* rewrites the Deployment's `configMapRef` to match. **Why on earth does Kustomize do that?**
2. Your `prod` overlay sets `namePrefix: prod-`, which turns `taskpulse-api` into `prod-taskpulse-api`. Inside that same overlay's `replicas:` block, should `name:` say **`taskpulse-api`** or **`prod-taskpulse-api`**?

> **Wait—why the ConfigMap hash suffix (and the two biggest Kustomize traps)?**
> In Kubernetes, editing a ConfigMap in place does **not** restart running Pods! By hashing the ConfigMap's contents into its name and updating the Deployment's `configMapRef`, Kustomize forces an **automatic rolling update** every time a config value changes!
>
> Watch out for these two traps when writing overlays:
> ```yaml
> ❌ Broken (duplicate ConfigMap error—base already created taskpulse-config!):
> configMapGenerator:
>   - name: taskpulse-config
>     literals: [APP_ENV=prod]
>
> ✅ Fixed (tells Kustomize to merge on top of base's generator!):
> configMapGenerator:
>   - name: taskpulse-config
>     behavior: merge
>     literals: [APP_ENV=prod]
> ```
> And for `replicas:` (and `patches:`), **always target the original `base/` name** (`taskpulse-api`), *not* `prod-taskpulse-api`—Kustomize matches transformers before applying `namePrefix`!

### Mission 3 — Build & Deploy the `dev` and `prod` Overlays

Complete both overlay files (without modifying `base/`!), preview them with `kubectl kustomize`, and apply them with `kubectl apply -k`:

1. **`starter/kustomize/overlays/dev/kustomization.yaml`**
   - `resources`: `../../base`
   - `namespace`: `ckad-m09-dev`
   - `namePrefix`: `dev-` (creates Deployment `dev-taskpulse-api` & Service `dev-taskpulse-svc`)
   - Replicas: `1` (targeting base name `taskpulse-api`)
   - Image: `taskpulse-api:1.0`
   - Running Pod env: `APP_ENV=dev` (via `configMapGenerator` on `taskpulse-config` with `behavior: merge`, or a patch)

2. **`starter/kustomize/overlays/prod/kustomization.yaml`**
   - `resources`: `../../base`
   - `namespace`: `ckad-m09-prod`
   - `namePrefix`: `prod-` (creates Deployment `prod-taskpulse-api` & Service `prod-taskpulse-svc`)
   - Replicas: `3` (targeting base name `taskpulse-api`)
   - Image: `taskpulse-api:2.0` (`newTag: "2.0"`)
   - Running Pod env: `APP_ENV=prod` (via `configMapGenerator` on `taskpulse-config` with `behavior: merge`, or a patch)

<details>
<summary>Stuck? Open a nudge</summary>

The top-level Kustomize fields you need inside each `kustomization.yaml` (`apiVersion: kustomize.config.k8s.io/v1beta1`, `kind: Kustomization`) are:
- `resources:` → `- ../../base`
- `namespace:` → `ckad-m09-dev` / `ckad-m09-prod`
- `namePrefix:` → `dev-` / `prod-`
- `replicas:` → list item with `name: taskpulse-api` and `count: 1` (or `3`)
- `images:` → list item with `name: taskpulse-api` and `newTag: "1.0"` (or `"2.0"`)
- `configMapGenerator:` → list item with `name: taskpulse-config`, `behavior: merge`, and `literals: ["APP_ENV=dev"]` (or `"APP_ENV=prod"`)

Always preview before applying:
```bash
kubectl kustomize starter/kustomize/overlays/dev
kubectl kustomize starter/kustomize/overlays/prod
```
Look at the generated ConfigMap name and notice how `envFrom.configMapRef.name` automatically updated to match!

</details>

### Watch What's Happening Under the Hood

Apply both overlays and watch two completely different environments spring from the exact same `base/`:

```bash
kubectl apply -k starter/kustomize/overlays/dev
kubectl apply -k starter/kustomize/overlays/prod

kubectl -n ckad-m09-dev  get deploy,pods,cm,svc -o wide
kubectl -n ckad-m09-prod get deploy,pods,cm,svc -o wide

DEV_POD=$(kubectl -n ckad-m09-dev get pod -l app=taskpulse-api -o jsonpath='{.items[0].metadata.name}')
PROD_POD=$(kubectl -n ckad-m09-prod get pod -l app=taskpulse-api -o jsonpath='{.items[0].metadata.name}')
kubectl -n ckad-m09-dev  exec "$DEV_POD"  -- python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/').read().decode())"
kubectl -n ckad-m09-prod exec "$PROD_POD" -- python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/').read().decode())"
```

Compare those two JSON outputs: `dev` runs `"version": "1.0"` with `"environment": "dev"`, while `prod` runs 3 replicas of `"version": "2.0"` with `"environment": "prod"`—without touching a single byte of `base/`!

---

## Verify & Lock It In

Run the automated verifier to validate your Helm release lifecycle and both live Kustomize environments:

```bash
./verify.sh
```

Wait until every check prints `[PASS]`, then review `solution/solution.md` to compare your Helm values and Kustomize overlays.

### Teach It Back (Active Recall)

Talk through these four scenarios before peeking:

1. **You installed Helm release `taskpulse` (rev 1) with `--set config.appEnv=staging`, upgraded to rev 2 with `--set replicaCount=3` (no `--reuse-values`), and then ran `helm rollback taskpulse 1`. What happened to `appEnv` at rev 2, and what is the current revision number after the rollback?**
   <details>
   <summary>Check your explanation</summary>
   At rev 2, <code>config.appEnv</code> reverted to the chart's default because <code>helm upgrade</code> resets omitted overrides unless you pass <code>--reuse-values</code> or a full <code>-f</code> values file. After rolling back to rev 1, <code>config.appEnv</code> is <code>staging</code> again and the new revision number is <strong>3</strong> (revisions only count upward).
   </details>

2. **You run `helm list` on the exam and see nothing, even though you know a chart is deployed somewhere in the cluster. Why, and where does Helm actually keep release state?**
   <details>
   <summary>Check your explanation</summary>
   <code>helm list</code> only searches your current namespace—run <code>helm list -A</code>. Helm v3 stores release history as Kubernetes <code>Secret</code> objects (<code>type: helm.sh/release.v1</code>) inside each release's own namespace.
   </details>

3. **Your Kustomize `prod` overlay fails to build with an error saying `taskpulse-config` already exists, and once you fix that, `prod-taskpulse-api` still has 1 replica instead of 3. What two classic overlay mistakes happened?**
   <details>
   <summary>Check your explanation</summary>
   First, overriding a base <code>configMapGenerator</code> requires <code>behavior: merge</code> (or <code>replace</code>). Second, <code>replicas:</code> must target the <strong>base</strong> Deployment name (<code>taskpulse-api</code>), not the prefixed name (<code>prod-taskpulse-api</code>).
   </details>

4. **Why does Kustomize hash the name of every ConfigMap created by `configMapGenerator` instead of reusing the same name?**
   <details>
   <summary>Check your explanation</summary>
   Because Deployments don't automatically restart Pods when an existing ConfigMap is edited in place. A new content-hashed name updates the Deployment's <code>configMapRef</code>, triggering a clean rolling update whenever configuration changes.
   </details>

---

**Up Next → Module 10:** You've mastered every single CKAD domain from containers and probes to zero-trust networking, Helm, and Kustomize. Next up is the **Full Timed CKAD Mock Exam**—time to put your speed and muscle memory to the test!
