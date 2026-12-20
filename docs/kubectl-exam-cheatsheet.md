# `kubectl` Exam Speed Guide — Think Fast, Type Less

You don't pass CKAD by typing 120 words per minute. You pass by **never typing YAML boilerplate in the first place**.

Think of `kubectl` as a scaffolding engine: let it spit out 90% of the valid YAML for you, open the file in your editor, change the 4 lines that actually matter, and apply it.

> [!NOTE]
> **Vocabulary Box — Key Terms on This Page**
> - **YAML Manifest** — A plain-text blueprint file describing what you want Kubernetes to run (indentation uses **2 spaces**, never tabs).
> - **Imperative vs. Declarative** — *Imperative* commands tell Kubernetes an action directly (`kubectl run ...`); *Declarative* commands apply a YAML file (`kubectl apply -f ...`). Our exam trick mixes both: generate YAML imperatively, tweak it, then apply declaratively.
> - **`--dry-run=client -o yaml`** — Tells `kubectl` *"don't create this in the cluster yet—just print the YAML locally"* so you can save it to a file.
> - **Context** — A saved cluster + user + namespace combo in `~/.kube/config` (switched with `kubectl config use-context`).

---

## 1. Your 30-Second Warmup Routine

Practice setting these up at the start of every lab session until your fingers type them automatically (you can run these exact lines in the first minute of the real exam):

```bash
source <(kubectl completion bash)
alias k=kubectl
complete -o default -F __start_kubectl k

export do="--dry-run=client -o yaml"
export now="--force --grace-period=0"
```

**Why each line pays off:**
- `k` + tab completion saves hundreds of keystrokes and prevents typos in Pod/Service names.
- `$do` (`--dry-run=client -o yaml`) tells `kubectl`: *"Don't send this to the cluster yet—just print the YAML you WOULD have sent."* Redirect that to a file and you have a flawless skeleton in 2 seconds.
- `$now` (`--force --grace-period=0`) deletes a stuck/terminating Pod instantly instead of making you stare at your screen for 30 seconds while Kubernetes waits for graceful shutdown.

> **2026 Exam Caveat (SSH & Aliases):** On the real CKAD exam, many questions tell you to `ssh <node>` into another host—custom exports like `$do` and `$now` **do not carry across SSH sessions**, though `k` (`kubectl`) is usually pre-configured. Always check `hostname` after `ssh`, and stay comfortable typing `--dry-run=client -o yaml` cleanly with Tab completion too!

If you edit YAML in `vim`, drop these 5 lines into `~/.vimrc` so tabs never break your indentation:

```vim
set tabstop=2
set shiftwidth=2
set expandtab
set autoindent
set number
```

### The 8 `vim` Shortcuts That Prevent YAML Disasters

Most early CKAD time-sinks are YAML indentation mistakes—not Kubernetes bugs. Practice these 8 commands in `vim` until they're automatic:

| Command | What It Does | Why It Matters on CKAD |
| :--- | :--- | :--- |
| `i` | Enter Insert mode | The `Insert` key is **disabled** in PSI Secure Browser—always use `i`. |
| `:set paste` | Turn off auto-indent while pasting | Prevents the infamous "staircase indentation" when pasting YAML from Firefox docs! (`:set nopaste` afterward) |
| `Shift + V` then arrows | Visual Line select | Highlights whole YAML blocks cleanly. |
| `>` or `<` *(in Visual mode)* | Indent / outdent selected block by 2 spaces | Fixes misaligned `volumeMounts` or `securityContext` blocks in 1 second! |
| `dd` / `5dd` | Delete current line / next 5 lines | Strips noisy `status:` or `managedFields` lines fast. |
| `yy` then `p` | Copy (yank) line and paste below | Duplicates env var or container blocks cleanly. |
| `u` / `Ctrl + R` | Undo / Redo | Instant safety net. |
| `/word` then `n` | Search forward (`n` = next match) | Jumps straight to `image:` or `ports:` in long exported YAML. |

---

## 2. The "Generate → Tweak → Apply" Workflow

Whenever a task asks for a resource with extra fields (volumes, probes, security contexts, env vars), don't copy a 50-line template from a webpage. Do this 3-step dance instead:

1. **Generate** the skeleton with `$do > file.yaml`
2. **Check** any forgotten field names with `k explain <kind>.<path>`
3. **Apply & Verify** with `k apply -f file.yaml` and `k get ...`

### Everyday Skeleton Generators

```bash
# Single Pod (with labels & port)
k run web --image=nginx:1.27-alpine --port=80 --labels="app=web,tier=fe" $do > pod.yaml

# One-shot Pod with custom command (note the '--' separator!)
k run worker --image=busybox:1.36 --restart=Never $do -- sh -c "sleep 3600" > worker.yaml

# Deployment
k create deploy api --image=taskpulse-api:1.0 --replicas=3 --port=8080 $do > deploy.yaml

# Job & CronJob (plus triggering a manual Job from an existing CronJob!)
k create job batch --image=taskpulse-worker:1.0 $do -- --mode=process > job.yaml
k create cronjob nightly --image=taskpulse-worker:1.0 --schedule="*/5 * * * *" $do -- --mode=report > cj.yaml
k create job manual-run --from=cronjob/nightly -n <ns>

# ConfigMap & Secret
k create cm app-cfg --from-literal=APP_ENV=prod --from-file=message.txt $do > cm.yaml
k create secret generic app-sec --from-literal=API_TOKEN=s3cr3t $do > secret.yaml

# Services (expose copies labels automatically from an existing Pod/Deployment!)
k expose deploy api --name=api-svc --port=80 --target-port=8080 $do > svc.yaml
k create svc nodeport api-np --tcp=80:8080 --node-port=30085 $do > np.yaml

# Ingress (note the '*' for pathType: Prefix!)
k create ingress app-ing --class=traefik --rule="taskpulse.local/api*=api-svc:80" $do > ing.yaml

# RBAC (ServiceAccount + Role + RoleBinding)
k create sa app-sa $do > sa.yaml
k create role pod-reader --verb=get,list,watch --resource=pods $do > role.yaml
k create rolebinding read-pods --role=pod-reader --serviceaccount=my-ns:app-sa $do > rb.yaml

# Governance & Availability (Quota, HPA, PodDisruptionBudget)
k create quota ns-quota --hard=pods=10,requests.cpu=2,requests.memory=2Gi $do > quota.yaml
k autoscale deploy api --cpu-percent=70 --min=2 --max=6 $do > hpa.yaml
k create pdb api-pdb --selector=app=taskpulse --min-available=2 $do > pdb.yaml
```

> **Quick tip:** Forget what flags a generator accepts? Run `k create ingress -h` or `k create role -h`. Every subcommand ends its help output with copy-ready examples!

### Fast Parallel Pod Edit Trick (When Recreating an Immutable Pod)

Standalone Pods won't let you edit `command`, `volumes`, or `resources` in place. Save 20–30 seconds per task by exporting, deleting in the background, editing, and recreating:

```bash
k get pod broken -n <ns> -o yaml > /tmp/broken.yaml
k delete pod broken -n <ns> --force --grace-period=0 &
vim /tmp/broken.yaml
k apply -f /tmp/broken.yaml
```
*(Or edit `/tmp/broken.yaml` first and run `k replace --force -f /tmp/broken.yaml` in one shot!)*

---

## 3. Ask the Cluster Instead of Googling (`kubectl explain`)

During the exam, `kubectl explain` is your superpower—it queries the **exact** API server you're being graded against, so it's never out of date:

```bash
# What resources exist, what are their shortnames, and what apiVersion do they use?
k api-resources

# Forgot where 'readOnlyRootFilesystem' or 'httpGet' lives?
k explain pod.spec.containers.securityContext
k explain pod.spec.containers.livenessProbe.httpGet

# Want to scan an entire subtree quickly? Pipe --recursive into grep!
k explain networkpolicy.spec --recursive
k explain deployment.spec.strategy --recursive
```

---

## 4. The 6 Diagnostic Commands You'll Use Every Day

When something isn't working, stop guessing and ask the cluster in this order:

```bash
# 1. What is the Pod's high-level state & restart count?
k get pods -n <ns> -o wide

# 2. What happened during scheduling, image pull, mounts, and probes? (Read the Events at the bottom!)
k describe pod <pod> -n <ns>

# 3. What did the app print before crashing? (-p shows the PREVIOUS crashed container!)
k logs <pod> -n <ns> -c <container> --previous

# 4. Chronological timeline of everything breaking in a namespace
k get events -n <ns> --sort-by='.lastTimestamp'

# 5. Did a Service actually find any healthy backend Pods?
k get endpointslices -n <ns> -l kubernetes.io/service-name=<svc>

# 6. Spin up a throwaway debug shell inside the cluster (auto-deletes when you exit!)
k run tmp --rm -it --restart=Never --image=busybox:1.36 -n <ns> -- sh
```

---

## 5. Fast Rollouts & Permission Checks

```bash
# Live rollout control
k set image deploy/api api=taskpulse-api:2.0 -n <ns>
k rollout status deploy/api -n <ns>
k rollout history deploy/api -n <ns>
k rollout undo deploy/api -n <ns>
k scale deploy/api --replicas=4 -n <ns>

# Test RBAC without guessing
k auth can-i list pods --as=system:serviceaccount:<ns>:<sa-name> -n <ns>
```
