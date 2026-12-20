# Module 09 — Application Packaging with Helm & Kustomize

> ⏱ **Estimated Duration:** ~2h *(reading + hands-on lab + verification)*
>
> *CKAD Focus: Application Deployment (20% of the exam) — Helm package lifecycle & Kustomize template-free overlays.*
> *Need a refresher on an earlier term? Check the [Plain-English Glossary](../../docs/glossary.md).*

---

## The Problem Today *(~5 min)*

In Module 08, you gave TaskPulse a clean Traefik front door and zero-trust Calico firewalls—all written by hand for one single namespace. Now leadership asks: *"Great! Ship TaskPulse to `dev` (1 replica, `v1.0`), `staging` (versioned releases we can roll back in one command), and `prod` (3 replicas, `v2.0`)—by Friday."*

Why do teams outgrow raw `kubectl apply -f` so fast?
- **Copy-paste drift:** If you copy `deployment.yaml`, `service.yaml`, and `configmap.yaml` into three folders (`dev/`, `staging/`, `prod/`), someone *will* update a `readinessProbe` or resource limit in `dev` and forget `prod`.
- **No atomic multi-resource rollbacks:** `kubectl rollout undo` only rolls back a *Deployment*—it will **not** roll back the ConfigMap or Service you changed alongside it!
- **Hard to share third-party apps:** Installing Traefik, Prometheus, or PostgreSQL by manually editing 25 raw YAML files is miserable.

Kubernetes solves multi-environment delivery with **two CKAD-tested tools** that take completely opposite approaches:

| Feature | **Helm v3** | **Kustomize** |
| :--- | :--- | :--- |
| **Mental Model** | **Package manager** (like `apt` or `brew` for Kubernetes) | **Transparent acetate overlays** layered on top of plain YAML |
| **How It Customizes YAML** | Go templates (`{{ .Values.replicaCount }}`) + `values.yaml` | Zero templates! Pure YAML `base/` + `overlays/` transformers & patches |
| **Release History & Rollbacks** | Built-in (`helm history`, `helm rollback`) stored as cluster `Secrets` | None built-in (delegated to Git + `kubectl apply -k`) |
| **CLI** | Separate `helm` binary | Built right into `kubectl` (`kubectl kustomize`, `kubectl apply -k`) |
| **Best For** | Packaging & sharing reusable apps / third-party charts with versioned releases | Managing your own team's `dev` / `staging` / `prod` manifests cleanly |

Today you'll master **both**—first installing, upgrading, and rolling back a local **Helm Chart**, then building clean `dev` and `prod` **Kustomize overlays** on top of one shared `base/`.

### First: Set the Stage

Reset the three target namespaces (`ckad-m09-helm`, `ckad-m09-dev`, and `ckad-m09-prod`) and inspect the local starter files:

```bash
cd ~/ckad-lab/modules/09-helm-and-kustomize
./setup.sh

find starter -maxdepth 4 -type f | sort
```

Everything in `starter/` is 100% local and offline—no external internet repos needed!

---

## Part 1: Installing a Package With a Settings Sheet (Helm v3 Install) *(~35 min)*

> [!NOTE]
> **Vocabulary Box — New Terms Here**
> - **Helm (v3)** — A client-side Kubernetes package manager (like `apt` or `brew`) that bundles multi-resource apps into one versioned unit you can install, upgrade, and roll back cleanly.
> - **Chart** — A Helm package directory containing metadata (`Chart.yaml`), default settings (`values.yaml`), and reusable Go-templated Kubernetes manifests (`templates/`).
> - **Go Template (`{{ .Values... }}`)** — Placeholder expressions inside a Chart's `templates/` files that the `helm` CLI fills in with your settings to produce plain Kubernetes YAML.
> - **`values.yaml`** — A Chart's default settings sheet (replica count, image tag, env vars) that you override per environment without editing the templates.
> - **Release** — One live, named installation of a Chart inside a specific namespace (you can install the same Chart twice under different release names or namespaces).
> - **Release Secret (`sh.helm.release.v1.<name>.v<rev>`)** — A Kubernetes `Secret` stored inside the release's namespace where Helm v3 records the exact rendered manifests and values for each revision.
> - **`--set` vs. `--set-string` vs. `-f`** — Ways to override `values.yaml`: `--set` overrides one key on the CLI, `--set-string` forces a string value (preventing YAML from turning `"1.0"` into float `1`), and `-f file.yaml` loads structured overrides from a YAML file.
> - **`helm template` / `helm lint`** — Offline safety checks: `helm lint` checks a Chart for syntax/structural issues, and `helm template` renders and prints the final YAML locally without touching the cluster.

### How Helm v3 Works Under the Hood

If you've ever used `apt` on Linux, you already understand the goal of Helm—and **Helm v3** is remarkably simple under the hood because there is **no hidden server running in the cluster** (old Helm v2 had an in-cluster server called Tiller, which was completely removed in v3).

When you run `helm install taskpulse ./starter/taskpulse-chart -n ckad-m09-helm -f my-values.yaml`, your local `helm` CLI executes 4 steps:

1. **Loads the Chart** (`Chart.yaml`, `values.yaml`, and all files inside `templates/`).
2. **Merges your settings** in strict priority order:
   ```text
   Highest priority:  --set / --set-string flags on the CLI
   Middle priority:   -f custom-values.yaml (later -f files override earlier ones)
   Lowest priority:   The Chart's built-in values.yaml defaults
   ```
3. **Renders Go templates into plain Kubernetes YAML.** For example, look at two real lines inside `starter/taskpulse-chart/templates/deployment.yaml`:
   ```yaml
   metadata:
     name: {{ .Release.Name }}-api                               # -> taskpulse-api
   spec:
     replicas: {{ .Values.replicaCount }}                        # -> 2
     template:
       metadata:
         annotations:
           checksum/config: {{ include (print $.Template.BasePath "/configmap.yaml") . | sha256sum }}
           # ^^ Clever Helm trick: hashes the rendered ConfigMap so editing config.appEnv
           #    automatically changes the Pod template and triggers a rolling restart!
       spec:
         containers:
           - name: api
             image: "{{ .Values.image.repository }}:{{ .Values.image.tag }}"  # -> "taskpulse-api:1.0"
   ```
4. **Applies the rendered YAML to the Kubernetes API server** (creating the Deployment, Service, and ConfigMap) and writes a compressed receipt—**Revision 1**—into a Kubernetes `Secret` named `sh.helm.release.v1.taskpulse.v1` inside namespace `ckad-m09-helm`!

```mermaid
flowchart LR
    Chart["Local Chart<br/>starter/taskpulse-chart/<br/>(Chart.yaml + templates/ + values.yaml)"] --> CLI["Helm v3 CLI<br/>Go Template Engine"]
    Values["Your Overrides<br/>(-f my-values.yaml / --set)"] --> CLI
    CLI -->|"Plain Rendered YAML"| API["Kubernetes API Server<br/>(Deployment + Service + ConfigMap)"]
    CLI -->|"Saves Versioned Receipt"| Secret["Release Secret (v1)<br/>sh.helm.release.v1.taskpulse.v1"]
```

> **Exam Trap — Watch Out for YAML Float Coercion on `"1.0"` and `"2.0"`!**
> When Helm parses `--set image.tag=1.0`, YAML's type parser can treat `1.0` as a floating-point number and render `taskpulse-api:1` instead of `taskpulse-api:1.0`—causing an instant `ImagePullBackOff`!
> ```bash
> ❌ Broken:  --set image.tag=1.0          # Can render taskpulse-api:1 (ImagePullBackOff!)
> ✅ Fixed:   --set-string image.tag=1.0   # Forces a string -> taskpulse-api:1.0
> ✅ Best:    -f my-values-v1.yaml         # Quote tag: "1.0" cleanly in YAML!
> ```
> Whenever you want to inspect the exact YAML Helm is *about* to send before touching the cluster, run **`helm template`** first—it's your X-ray goggles!

---

### Worked Example — Inspecting, Previewing & Installing a Chart

Suppose you have a local chart at `./billing-chart` whose default `values.yaml` has `replicaCount: 1`, `image.tag: "1.0"`, and `config.appEnv: "default"`. To deploy release `billing` into namespace `finance` with 2 replicas, tag `"1.0"`, and `appEnv: "staging"`:

**1. Create a clean override file (`billing-values-v1.yaml`):**
```yaml
# Only include keys you want to override — everything else inherits from the chart's values.yaml!
replicaCount: 2                  # <-- Overrides default replicaCount: 1

image:
  tag: "1.0"                     # <-- Quoted string prevents float coercion!

config:
  appEnv: "staging"              # <-- Rendered into the ConfigMap's APP_ENV key
```

**2. Validate & X-ray offline (touches nothing in the cluster):**
```bash
helm lint ./billing-chart                                                 # Checks chart syntax
helm template billing ./billing-chart -n finance -f billing-values-v1.yaml # Prints rendered YAML
```

**3. Install and wait for Pods to become Ready:**
```bash
helm install billing ./billing-chart -n finance -f billing-values-v1.yaml --wait
```

---

### Mission 1 — Install TaskPulse v1 via Helm (`ckad-m09-helm`)

**Goal:** Install `./starter/taskpulse-chart` into namespace `ckad-m09-helm` as release `taskpulse` with `replicaCount: 2`, `image.tag: "1.0"`, and `config.appEnv: "helm-staging"`.

#### Step 1: Inspect the Chart and Lint It
Peek at the chart's default `values.yaml` and templates so nothing feels like magic:

```bash
cat starter/taskpulse-chart/values.yaml
cat starter/taskpulse-chart/templates/configmap.yaml
helm lint ./starter/taskpulse-chart
```

Notice in `values.yaml` that defaults are `replicaCount: 1`, `image.tag: "1.0"`, and `config.appEnv: "default"`.

#### Step 2: Write Your v1 Values File (`my-values-v1.yaml`)
Using a small `-f` values file avoids float coercion and makes upgrades super clean (you'll also see the equivalent `--set` flags right below for exam speed):

```bash
cat <<'EOF' > my-values-v1.yaml
replicaCount: 2

image:
  repository: taskpulse-api
  tag: "1.0"
  pullPolicy: IfNotPresent

config:
  appEnv: "helm-staging"
EOF
```

*(Exam shortcut equivalent using CLI flags — notice `--set-string` on `image.tag`!)*
```bash
# Equivalent flags (don't run yet — preview first in Step 3!):
# --set replicaCount=2 --set-string image.tag=1.0 --set config.appEnv=helm-staging
```

#### Step 3: X-Ray the Rendered YAML With `helm template`
Always preview before installing:

```bash
helm template taskpulse ./starter/taskpulse-chart \
  -n ckad-m09-helm \
  -f my-values-v1.yaml
```

Scan the output and verify:
- ConfigMap `taskpulse-config` has `APP_ENV: "helm-staging"`
- Deployment `taskpulse-api` has `replicas: 2` and `image: "taskpulse-api:1.0"` (NOT `:1`!)

#### Step 4: Install Release `taskpulse` (`--wait`)
Now install it into `ckad-m09-helm` (`--wait` pauses until both Pods pass their `readinessProbe`):

```bash
helm install taskpulse ./starter/taskpulse-chart \
  -n ckad-m09-helm \
  -f my-values-v1.yaml \
  --wait
```

Look at the custom banner printed at the bottom—that comes from `starter/taskpulse-chart/templates/NOTES.txt`!

#### Step 5: Watch What's Happening Under the Hood
List your release, inspect the hidden Helm release Secret sitting right inside `ckad-m09-helm`, and query a live Pod:

```bash
helm list -n ckad-m09-helm
kubectl -n ckad-m09-helm get deploy,pods,cm,svc,secrets

POD=$(kubectl -n ckad-m09-helm get pod -l app.kubernetes.io/instance=taskpulse -o jsonpath='{.items[0].metadata.name}')
kubectl -n ckad-m09-helm exec "$POD" -- python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/').read().decode())"
```

Expected output:
- `helm list -n ckad-m09-helm` shows `NAME: taskpulse`, `REVISION: 1`, `STATUS: deployed`.
- `get secrets` shows **`sh.helm.release.v1.taskpulse.v1`** (`TYPE: helm.sh/release.v1`)—that's Helm's receipt!
- The Pod JSON reports `"version": "1.0"` and `"environment": "helm-staging"`.

*(Quick exam tip: `helm list` only checks your current namespace! If you ever can't find a release on the exam, run `helm list -A`.)*

---

## Part 2: Upgrades, Value Amnesia & Time-Travel Rollbacks *(~25 min)*

> [!NOTE]
> **Vocabulary Box — New Terms Here**
> - **Release Revision** — An ever-increasing integer (`1`, `2`, `3`...) stamped onto every install, upgrade, or rollback of a Helm release so you always keep an unbroken audit trail.
> - **`helm upgrade`** — Re-renders a Chart with updated values or templates, diffs every resource against the live cluster, applies only what changed, and writes the next Release Revision Secret.
> - **`--reuse-values` vs. `--reset-values`** — Controls how `helm upgrade` treats overrides from the previous revision: `--reuse-values` keeps previous overrides and merges your new `--set` flags on top, whereas omitting it (default `--reset-values` behavior) drops previous overrides and resets any unmentioned key back to the Chart's `values.yaml` default!
> - **`helm history`** — Prints the complete revision timeline of a release, showing each revision's status (`deployed` or `superseded`) and description.
> - **`helm rollback <release> <revision>`** — Restores all Kubernetes resources (Deployments, ConfigMaps, Services) back to an earlier revision's exact state by creating a **brand-new** revision number (e.g., rolling back from Rev `2` to Rev `1` creates Rev `3`).

### How Upgrades & Rollbacks Work Under the Hood

When you run `helm upgrade`, Helm doesn't just patch one Deployment field. It re-renders the **entire chart**, compares the new manifests against the previous Revision Secret and the live cluster, updates every modified object (Deployments, ConfigMaps, Services), marks Revision 1's Secret as `superseded`, and saves a brand-new Revision 2 Secret (`sh.helm.release.v1.taskpulse.v2`) as `deployed`.

### Before You Run It — Predict!

Two quick mental checks before running `helm upgrade`:

1. Suppose you upgrade `taskpulse` by running `helm upgrade taskpulse ./starter/taskpulse-chart -n ckad-m09-helm --set replicaCount=3 --set-string image.tag=2.0`—**without** passing `config.appEnv` or `--reuse-values`. **Predict:** What will `APP_ENV` become inside the new Pods?
2. After upgrading to Revision `2`, suppose you test rolling back with `helm rollback taskpulse 1`. **Predict:** Does `helm history` go back down to Revision `1`, or does it create Revision **`3`**?

> **Wait—why does `helm upgrade` suffer from "Value Amnesia"?**
> By default, `helm upgrade` starts fresh from the Chart's built-in `values.yaml` and *only* applies the `-f` / `--set` overrides you pass right now! Any earlier `--set` override you forgot to repeat (like `config.appEnv=helm-staging`) silently reverts to `"default"`!
>
> ```bash
> ❌ Broken (Value Amnesia!):
>   helm upgrade taskpulse ./starter/taskpulse-chart -n ckad-m09-helm \
>     --set replicaCount=3 --set-string image.tag=2.0
>   # Silently resets config.appEnv back to "default"!
>
> ✅ Fixed Option A (CLI quick-tweak — preserve previous overrides):
>   helm upgrade taskpulse ./starter/taskpulse-chart -n ckad-m09-helm \
>     --reuse-values --set replicaCount=3 --set-string image.tag=2.0 --wait
>
> ✅ Fixed Option B (Production best practice — complete declarative values file):
>   helm upgrade taskpulse ./starter/taskpulse-chart -n ckad-m09-helm \
>     -f my-values-v2.yaml --wait
> ```
> And Helm revision numbers **only ever count upward** (an append-only audit log):
> ```text
> Rev 1 (v1.0, 2 replicas) ──upgrade──► Rev 2 (v2.0, 3 replicas)
>                                             │
>                                      rollback to 1
>                                             ▼
>                                       Rev 3 (v1.0, 2 replicas)
>                                             │
>                                      rollback to 2
>                                             ▼
>                                       Rev 4 (v2.0, 3 replicas)
> ```

---

### Mission 2 — Upgrade to v2 & Practice Rollback (`ckad-m09-helm`)

**Goal:** Upgrade release `taskpulse` in `ckad-m09-helm` to `replicaCount: 3`, `image.tag: "2.0"`, while **preserving** `config.appEnv: "helm-staging"` (and practice a full live rollback drill!).

#### Step 1: Write Your v2 Values File (`my-values-v2.yaml`)
Notice how keeping `config.appEnv: "helm-staging"` explicitly in `my-values-v2.yaml` eliminates value amnesia completely:

```bash
cat <<'EOF' > my-values-v2.yaml
replicaCount: 3

image:
  repository: taskpulse-api
  tag: "2.0"
  pullPolicy: IfNotPresent

config:
  appEnv: "helm-staging"
EOF
```

#### Step 2: Run `helm upgrade` to Revision 2
```bash
helm upgrade taskpulse ./starter/taskpulse-chart \
  -n ckad-m09-helm \
  -f my-values-v2.yaml \
  --wait
```

Inspect the revision timeline, stored user values, and live Pods:

```bash
helm history taskpulse -n ckad-m09-helm
helm get values taskpulse -n ckad-m09-helm
kubectl -n ckad-m09-helm get deploy taskpulse-api -o wide
```

Expected output:
- `helm history` shows Rev `1` (`superseded`) and Rev `2` (`deployed`).
- `get deploy` shows `READY: 3/3` and `IMAGES: taskpulse-api:2.0`.

Verify the live Pod reports **both** `"version": "2.0"` AND `"environment": "helm-staging"`:

```bash
POD=$(kubectl -n ckad-m09-helm get pod -l app.kubernetes.io/instance=taskpulse -o jsonpath='{.items[0].metadata.name}')
kubectl -n ckad-m09-helm exec "$POD" -- python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/').read().decode())"
```

#### Step 3: Practice Time-Travel Rollback (Creates Rev 3 → Rev 4!)
Experience Helm's append-only revision ledger live—roll back to Revision 1 (`v1.0`, 2 replicas), watch Revision 3 appear, then roll back to Revision 2 (`v2.0`, 3 replicas) so your final state satisfies `./verify.sh`:

```bash
# Roll back to Revision 1 (creates Revision 3!)
helm rollback taskpulse 1 -n ckad-m09-helm --wait
helm history taskpulse -n ckad-m09-helm
kubectl -n ckad-m09-helm get deploy taskpulse-api -o wide

# Now restore v2 by rolling back to Revision 2 (creates Revision 4!)
helm rollback taskpulse 2 -n ckad-m09-helm --wait
helm history taskpulse -n ckad-m09-helm
kubectl -n ckad-m09-helm get deploy taskpulse-api -o wide
```

Look at `helm history`:
```text
REVISION  STATUS      CHART            APP VERSION  DESCRIPTION
1         superseded  taskpulse-0.1.0  1.0          Install complete
2         superseded  taskpulse-0.1.0  1.0          Upgrade complete
3         superseded  taskpulse-0.1.0  1.0          Rollback to 1
4         deployed    taskpulse-0.1.0  1.0          Rollback to 2
```

Every change—and every rollback—is cleanly recorded in the cluster (`sh.helm.release.v1.taskpulse.v1` through `.v4`), and your Deployment is back at `3/3 Ready` running `taskpulse-api:2.0` with `APP_ENV=helm-staging`!

### Real CKAD Helm Scenarios Beyond Local Charts

In this lab we used an offline local chart (`./starter/taskpulse-chart`) so everything runs with zero internet dependency. On the actual CKAD exam, you will frequently run into **four extra Helm workflows** that trip candidates up under time pressure—keep these commands at your fingertips:

1. **Finding Hidden or Broken Releases Across *All* Namespaces (`-A` and `--all`):**
   Default `helm list` only shows **`deployed`** releases in your **current namespace**—meaning a crashed or stuck release in another namespace is completely invisible unless you add **`-A`** (all namespaces) and **`--all`** (all statuses, including `failed`, `pending-install`, and `pending-upgrade`)!
   ```bash
   helm list -A            # Shows deployed releases across every namespace
   helm list -A --all      # Reveals failed / pending-install / uninstalled releases too!
   ```

2. **Working With Remote Chart Repositories (`repo add`, `repo update`, `search repo`):**
   When an exam question asks you to install or upgrade a chart from a remote repository (e.g., Bitnami or an internal repo URL), always **add**, **refresh the index**, and **inspect available versions** first:
   ```bash
   helm repo add myrepo https://charts.example.com/repo
   helm repo update                              # Always refresh local index before searching/installing!
   helm search repo myrepo/nginx --versions      # Lists BOTH CHART VERSION and APP VERSION columns
   ```

3. **Critical Exam Trap — Chart `--version` ≠ App `image.tag`!**
   Every `Chart.yaml` carries **two completely different version numbers**: `version:` (the **Helm chart package version**, passed via `--version`) and `appVersion:` (the **application version** inside the container, overridden via values like `image.tag`). Mixing them up is one of the top Helm mistakes on the exam:
   ```bash
   # ❌ Broken: Passing an app image tag (e.g. 1.25.0) to --version when the chart package is 15.4.0
   #    fails with "chart ... version 1.25.0 not found"!
   helm install web myrepo/nginx --version 1.25.0

   # ✅ Fixed: Match --version to the CHART VERSION column from `helm search repo --versions`,
   #    and use --set-string / -f to override the application's image.tag if requested!
   helm install web myrepo/nginx -n web-ns --version 15.4.0 --set-string image.tag=1.25.0
   ```

4. **Cleanly Removing a Broken or Obsolete Release (`helm uninstall`):**
   If a prompt asks you to delete a failed or unused Helm release (don't try deleting its Deployments manually with `kubectl`—that leaves orphaned Release Secrets behind!):
   ```bash
   helm uninstall <release-name> -n <namespace>
   ```

---

## Part 3: Transparent Acetate Layers (Kustomize `base/` + `overlays/`) *(~45 min)*

> [!NOTE]
> **Vocabulary Box — New Terms Here**
> - **Kustomize** — A template-free Kubernetes configuration engine built directly into `kubectl` (`kubectl apply -k`) that adapts plain YAML for multiple environments using layered overlays.
> - **`base/` vs. `overlays/`** — Standard Kustomize folder layout where `base/` contains clean, plain, deployable YAML shared across all environments, and `overlays/` (`dev/`, `prod/`) holds tiny environment-specific `kustomization.yaml` sheets layered on top without ever modifying `base/`.
> - **`kustomization.yaml`** — The control file inside each `base/` or `overlays/<env>/` directory declaring which `resources` to load and which transformations to apply.
> - **`namePrefix`** — A Kustomize transformer that prepends a string (such as `dev-` or `prod-`) to every resource name and automatically updates internal references (like a Deployment's `configMapRef`).
> - **`images` override** — A `kustomization.yaml` transformer that swaps an image's repository or tag (`newTag: "2.0"`) across every Pod/Deployment referencing it—no patch needed.
> - **`replicas` override** — A `kustomization.yaml` transformer that overrides a Deployment's `spec.replicas`—**always matching the original `base/` name** (`taskpulse-api`), *before* `namePrefix` is added!
> - **`configMapGenerator` (and Content-Hash Suffix)** — Generates a ConfigMap from literals or files and appends a short hash of its contents (e.g. `prod-taskpulse-config-8f9k2m7b4c`) while automatically updating Deployment `configMapRef` fields—forcing a zero-downtime rolling Pod restart whenever config changes!
> - **`behavior: merge`** — Tells an overlay's `configMapGenerator` to merge its keys on top of an existing `base/` ConfigMap instead of failing with a duplicate-name error.
> - **Strategic Merge Patch (`patches:`)** — A partial YAML snippet Kustomize merges into a matching base resource using Kubernetes schema awareness (useful for arbitrary fields like CPU limits or probes).
> - **`kubectl kustomize <dir>` vs. `kubectl apply -k <dir>`** — `kubectl kustomize` renders and prints the final YAML locally (dry-run preview), while `kubectl apply -k` renders *and* applies it to the cluster.

### How Kustomize Works Under the Hood

Helm is fantastic when distributing packaged apps with release rollbacks, but Go templates (`{{ .Values... }}`, `{{- toYaml ... | nindent 12 }}`) can quickly turn simple YAML into hard-to-read bracket soup.

**Kustomize** takes the opposite philosophy: **zero template syntax!**
- Your `base/` folder contains **100% valid, plain Kubernetes YAML** (`deployment.yaml`, `service.yaml`) that you could apply directly on its own.
- Each environment (`overlays/dev/`, `overlays/prod/`) is a **transparent acetate sheet** (`kustomization.yaml`) placed over `base/` that only lists what differs for that environment!

Look at our starter directory tree:

```text
starter/kustomize/
├── base/
│   ├── kustomization.yaml   # Plain baseline + configMapGenerator (APP_ENV=base)
│   ├── deployment.yaml      # Plain valid Deployment: taskpulse-api (1 replica, tag 1.0)
│   └── service.yaml         # Plain valid Service: taskpulse-svc
└── overlays/
    ├── dev/
    │   └── kustomization.yaml   # Sheet #1: ckad-m09-dev, prefix dev-, 1 replica, 1.0, APP_ENV=dev
    └── prod/
        └── kustomization.yaml   # Sheet #2: ckad-m09-prod, prefix prod-, 3 replicas, 2.0, APP_ENV=prod
```

Inspect `base/` first so you see the exact base resource names (remember: **never edit `base/`**!):

```bash
cat starter/kustomize/base/kustomization.yaml
cat starter/kustomize/base/deployment.yaml
```

Notice the exact base names:
- Deployment name: **`taskpulse-api`** (references ConfigMap **`taskpulse-config`** under `envFrom.configMapRef.name`)
- Service name: **`taskpulse-svc`**
- Generated ConfigMap name: **`taskpulse-config`** (with `APP_ENV=base` and `GREETING_MESSAGE=Welcome to TaskPulse via Kustomize`)

### Before You Run It — Predict!

Look closely at `starter/kustomize/base/kustomization.yaml`—it uses `configMapGenerator` to build `taskpulse-config`.

**Pause and predict:**
1. When you render an overlay with `kubectl kustomize`, Kustomize appends a weird 10-character suffix like `dev-taskpulse-config-7g9k4m2b8c` to the ConfigMap name *and* rewrites the Deployment's `envFrom.configMapRef.name` to that exact same hashed name. **Why on earth does Kustomize do that?**
2. Your `prod` overlay sets `namePrefix: prod-`, which turns Deployment `taskpulse-api` into `prod-taskpulse-api`. Inside that same overlay's `replicas:` block, should `name:` say **`taskpulse-api`** or **`prod-taskpulse-api`**?

> **Wait—why the ConfigMap hash suffix (and the two biggest Kustomize traps)?**
> In Kubernetes, editing an existing ConfigMap in place does **not** restart running Pods—their `envFrom` variables stay frozen with old values! By hashing the ConfigMap's contents into its name (`taskpulse-config-<hash>`) and rewriting the Deployment's `configMapRef.name` automatically, Kustomize changes the Pod template whenever a config literal changes—triggering a **clean, automatic rolling update**!
>
> Watch out for these two classic overlay traps:
> ```yaml
> # ❌ Trap 1 — Missing `behavior: merge` (fails with "id already exists" because base created taskpulse-config!):
> configMapGenerator:
>   - name: taskpulse-config
>     literals:
>       - APP_ENV=prod
>
> # ✅ Fixed — `behavior: merge` overrides APP_ENV while keeping GREETING_MESSAGE from base!
> configMapGenerator:
>   - name: taskpulse-config
>     behavior: merge
>     literals:
>       - APP_ENV=prod
> ```
> ```yaml
> # ❌ Trap 2 — Using the prefixed name in `replicas:` (silently does NOTHING — Deployment stays at 1 replica!):
> namePrefix: prod-
> replicas:
>   - name: prod-taskpulse-api   # WRONG! Kustomize matches `replicas:` BEFORE applying `namePrefix:`!
>     count: 3
>
> # ✅ Fixed — ALWAYS target the original `base/` name!
> namePrefix: prod-
> replicas:
>   - name: taskpulse-api        # RIGHT! Matches base Deployment, then namePrefix renames it to prod-taskpulse-api!
>     count: 3
> ```

---

### Worked Example — Anatomy of a Kustomize Overlay (`overlays/staging/kustomization.yaml`)

Before editing `dev` and `prod`, study this complete, line-by-line annotated overlay for a fictional **`staging`** environment layering on top of `../../base`:

```yaml
apiVersion: kustomize.config.k8s.io/v1beta1  # <-- Standard Kustomization API version
kind: Kustomization

resources:
  - ../../base                               # <-- Relative path to the shared base/ directory

namespace: ckad-m09-staging                  # <-- Stamps metadata.namespace on every rendered object
namePrefix: staging-                         # <-- Prepends 'staging-' to Deployment, Service, & ConfigMap names

replicas:
  - name: taskpulse-api                      # <-- MUST be the original base/ Deployment name!
    count: 2                                 # <-- Overrides base's replicas: 1 -> 2

images:
  - name: taskpulse-api                      # <-- Matches container image name in base/deployment.yaml
    newTag: "2.0"                            # <-- Rewrites taskpulse-api:1.0 -> taskpulse-api:2.0 (quote strings!)

configMapGenerator:
  - name: taskpulse-config                   # <-- Matches base's configMapGenerator name
    behavior: merge                          # <-- Merges APP_ENV into base's ConfigMap (keeps GREETING_MESSAGE!)
    literals:
      - APP_ENV=staging                      # <-- Overrides APP_ENV=base -> APP_ENV=staging (+ recalculates hash!)
```

Previewing & applying any overlay takes just two built-in `kubectl` commands:
```bash
kubectl kustomize starter/kustomize/overlays/staging   # Preview rendered YAML (does NOT touch cluster)
kubectl apply -k starter/kustomize/overlays/staging    # Render AND apply to cluster
```

---

### Mission 3 — Build & Deploy the `dev` and `prod` Overlays

**Goal:** Complete both `starter/kustomize/overlays/dev/kustomization.yaml` and `starter/kustomize/overlays/prod/kustomization.yaml` (without editing `base/`!), preview them with `kubectl kustomize`, and deploy them with `kubectl apply -k`.

#### Step 1 (Full Guided Walkthrough) — Build, Preview & Apply the `dev` Overlay

1. Peek at the skeleton currently in `starter/kustomize/overlays/dev/kustomization.yaml`:
   ```bash
   cat starter/kustomize/overlays/dev/kustomization.yaml
   ```

2. Replace `starter/kustomize/overlays/dev/kustomization.yaml` with the completed `dev` overlay:
   ```bash
   cat <<'EOF' > starter/kustomize/overlays/dev/kustomization.yaml
   apiVersion: kustomize.config.k8s.io/v1beta1
   kind: Kustomization

   resources:
     - ../../base

   namespace: ckad-m09-dev
   namePrefix: dev-

   replicas:
     - name: taskpulse-api
       count: 1

   images:
     - name: taskpulse-api
       newTag: "1.0"

   configMapGenerator:
     - name: taskpulse-config
       behavior: merge
       literals:
         - APP_ENV=dev
   EOF
   ```

3. **Preview the rendered YAML first** with `kubectl kustomize`:
   ```bash
   kubectl kustomize starter/kustomize/overlays/dev
   ```
   Look closely at the rendered output! Notice four magical things Kustomize did automatically:
   - Every resource has `namespace: ckad-m09-dev`.
   - The ConfigMap is named `dev-taskpulse-config-<10-char-hash>` and contains **both** `APP_ENV: dev` (from your overlay) AND `GREETING_MESSAGE: Welcome to TaskPulse via Kustomize` (preserved from `base/` thanks to `behavior: merge`!).
   - The Deployment is named `dev-taskpulse-api` and its `envFrom[0].configMapRef.name` was **automatically rewritten** to `dev-taskpulse-config-<10-char-hash>`!
   - The Service is named `dev-taskpulse-svc`.

4. **Apply the `dev` overlay** and verify it's live:
   ```bash
   kubectl apply -k starter/kustomize/overlays/dev
   kubectl -n ckad-m09-dev rollout status deployment/dev-taskpulse-api --timeout=60s
   kubectl -n ckad-m09-dev get deploy,pods,cm,svc -o wide

   DEV_POD=$(kubectl -n ckad-m09-dev get pod -l app=taskpulse-api -o jsonpath='{.items[0].metadata.name}')
   kubectl -n ckad-m09-dev exec "$DEV_POD" -- python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/').read().decode())"
   ```
   Expected JSON: `"version": "1.0"` and `"environment": "dev"`!

#### Step 2 (Your Turn — Small Guided Tweak!) — Build, Preview & Apply the `prod` Overlay

Now open `starter/kustomize/overlays/prod/kustomization.yaml` and create the `prod` overlay using the exact same structure as `dev`, tweaking just the **5 environment values**:

- `namespace`: **`ckad-m09-prod`**
- `namePrefix`: **`prod-`**
- `replicas`: target base name **`taskpulse-api`** with `count: 3`
- `images`: target **`taskpulse-api`** with `newTag: "2.0"` (quoted string!)
- `configMapGenerator`: target **`taskpulse-config`** with `behavior: merge` and `APP_ENV=prod`

Edit `starter/kustomize/overlays/prod/kustomization.yaml` now!

<details>
<summary>Check your YAML for overlays/prod/kustomization.yaml</summary>

```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization

resources:
  - ../../base

namespace: ckad-m09-prod
namePrefix: prod-

replicas:
  - name: taskpulse-api
    count: 3

images:
  - name: taskpulse-api
    newTag: "2.0"

configMapGenerator:
  - name: taskpulse-config
    behavior: merge
    literals:
      - APP_ENV=prod
```

</details>

#### Step 3: Preview, Apply & Compare Both Environments Live
Preview `prod` first to verify `replicas: 3`, `image: taskpulse-api:2.0`, `prod-taskpulse-api`, and `APP_ENV: prod`:

```bash
kubectl kustomize starter/kustomize/overlays/prod
```

Now apply `prod` and inspect both environments side-by-side:

```bash
kubectl apply -k starter/kustomize/overlays/prod
kubectl -n ckad-m09-prod rollout status deployment/prod-taskpulse-api --timeout=60s

kubectl -n ckad-m09-dev  get deploy,pods,cm,svc -o wide
kubectl -n ckad-m09-prod get deploy,pods,cm,svc -o wide

PROD_POD=$(kubectl -n ckad-m09-prod get pod -l app=taskpulse-api -o jsonpath='{.items[0].metadata.name}')
kubectl -n ckad-m09-prod exec "$PROD_POD" -- python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/').read().decode())"
```

Compare those two live environments: `ckad-m09-dev` runs 1 replica of `v1.0` with `"environment": "dev"`, while `ckad-m09-prod` runs 3 replicas of `v2.0` with `"environment": "prod"`—generated from the **exact same untouched `base/`**!

---

## Verify & Lock It In *(~10 min)*

Run the automated verifier to validate your Helm release lifecycle and both live Kustomize environments:

```bash
./verify.sh
```

Wait until every check prints `[PASS]`, then review `solution/solution.md` to compare your Helm values and Kustomize overlays.

### Teach It Back (Active Recall)

Talk through these four scenarios out loud before peeking:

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

**Up Next → Module 10:** You've mastered every single CKAD domain from containers and probes to zero-trust networking, Helm, and Kustomize. Next up is the **Full Timed CKAD Mock Exam**—time to put your speed and muscle memory to the test without training wheels!
