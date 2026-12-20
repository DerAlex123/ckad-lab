# How to Study for CKAD (Without Forgetting Everything Tomorrow)

If you sit down and read Kubernetes documentation cover-to-cover, your brain will quietly throw away 80% of it by next Tuesday. That isn't a personal flaw—it's just how human memory works. Brains don't store isolated facts; they store **answers to problems you actually struggled with**.

This guide gives you a self-paced, brain-friendly way to move through **Modules 00–10** so the knowledge sticks—and translates directly into speed on the live 2-hour CKAD exam.

---

## What the CKAD Exam Actually Feels Like

First, drop any anxiety about trick trivia questions. There is **no multiple choice** on the CKAD.

You get a Linux terminal, live Kubernetes clusters (v1.37), an in-browser copy of the official Kubernetes and Helm documentation, **2 hours**, and roughly **15–20 practical tasks**. Score **66% or higher** and you pass.

That changes *how* you should study:
- **Never memorize giant YAML schemas.** You have `kubectl explain` and `kubernetes.io/docs` right in front of you.
- **Do internalize mental models.** If you truly understand *how* a Service finds Pods via labels and `readinessProbe`, you can fix a broken Service in 30 seconds even if you've never seen that exact bug before.
- **Build terminal fluency early.** The real enemy on exam day isn't difficulty—it's running out of time because you hand-typed 40 lines of YAML and fought a 2-space indentation error.

### Where Your Exam Points Come From (CNCF CKAD v1.37)

Think of the five official domains as a rough map of where to spend your energy:

- **Environment, Configuration & Security (25% — biggest slice!):** ConfigMaps, Secrets, ServiceAccounts, RBAC, SecurityContexts, resource requests/limits/quotas, and CRDs. *(Modules 02 & 06)*
- **Application Design & Build (20%):** Building container images, choosing the right workload (`Pod`, `Deployment`, `DaemonSet`, `Job`, `CronJob`), multi-container Pods, and storage volumes. *(Modules 00–03)*
- **Application Deployment (20%):** Rolling updates, rollbacks, Blue/Green & Canary releases, Helm, and Kustomize. *(Modules 04 & 09)*
- **Services & Networking (20%):** Exposing apps with Services, CoreDNS, Ingress rules, and NetworkPolicies. *(Modules 07 & 08)*
- **Observability & Maintenance (15%):** Health probes, logs, resource monitoring (`kubectl top`), live debugging, and fixing deprecated APIs. *(Module 05—and practiced everywhere)*

---

## Four Habits That Make Material Stick

### 1. Read the Theory & Worked Example First — Don't Rush to the Terminal
Each part of a module gives you the full background story, a Vocabulary Box, and an annotated worked example showing *why* each line exists. Take 5–10 unhurried minutes to read it until the mental picture clicks, *then* walk through the guided steps in your terminal.

### 2. Type Along Instead of Blindly Copying
Modules `00`–`09` deliberately give you clear step-by-step guidance so you're never stuck wondering where to start. To make sure your brain actually absorbs it, **type the commands and YAML edits yourself** (or use `kubectl ... --dry-run=client -o yaml` to generate skeletons) and read the *"What's Happening Right Now"* notes after every command.

### 3. Do the "24-Hour Cold Replay"
At the start of your next study session, spend 5 minutes repeating one small step from *yesterday's* module with fewer glances at the guide. That tiny retrieval check builds exam confidence far faster than forcing yourself to struggle blind on day one.

### 4. Keep a "Mistake Notebook" & Save Exam Pressure for Module 10
Treat Modules `00`–`09` as your safe, well-guided workshop—and keep a tiny text file or notebook of **every error you hit** (what broke, why, and how you fixed it). Recent first-attempt CKAD passers call a personal mistake log their single highest-ROI study tool. Once you finish Modules `00`–`09`, add **10-minute daily speed drills** (recreating a Pod + ConfigMap, a CronJob, or a NetworkPolicy from scratch), then take off the training wheels in **Module 10 (`10-mock-exam`)** and read **[CKAD Exam-Day Playbook](exam-day-playbook.md)** before booking your exam!

---

## Your Self-Paced Four-Act Roadmap

Because you're studying at your own pace, ignore calendar dates and instead use **readiness gates** to decide when to move forward.

### Act 1 — Getting Comfortable on the Ground *(Modules 00 → 02)*
You start from Linux and bridge cleanly into Docker and core Kubernetes primitives:
- **Module 00 (Containers & Docker):** Demystifies containers using Linux concepts you already know, then builds the real **TaskPulse** images you'll use for the rest of the course.
- **Module 01 (Pods & `kubectl` Speed):** Teaches why Kubernetes wraps containers in Pods and builds the `--dry-run=client -o yaml` speed habit from day one.
- **Module 02 (Config, Secrets & Storage):** Separates code from configuration and makes data survive crashes.

> **Move to Act 2 when:** You can generate a Pod YAML from the CLI in under 30 seconds, wire in a ConfigMap/Secret without copy-pasting, and explain why a container loses files on restart unless a volume is mounted.

### Act 2 — Running Real Production Workloads *(Modules 03 → 05)*
Now TaskPulse grows up from a toy Pod into a resilient service:
- **Module 03 (Multi-Container & Batch):** Sidecars, init containers, node-wide DaemonSets, and batch Jobs/CronJobs.
- **Module 04 (Deployments & Release Strategies):** Zero-downtime rolling updates, instant rollbacks, Blue/Green cutovers, and 80/20 Canaries.
- **Module 05 (Observability & Debugging):** Health probes (`startup`, `readiness`, `liveness`), live failure diagnosis on 4 broken workloads, and upgrading deprecated YAML.

> **Move to Act 3 when:** Someone can hand you any broken Pod (`Pending`, `CrashLoopBackOff`, `ImagePullBackOff`, `OOMKilled`) and you immediately know the 2–3 commands to uncover the root cause.

### Act 3 — Locking Down, Connecting & Packaging *(Modules 06 → 09)*
This is where the heaviest CKAD exam domains live:
- **Module 06 (Security, RBAC, Quotas & CRDs):** Least-privilege access, non-root read-only containers, namespace budgets, node affinity, and custom API resources.
- **Module 07 (Services & CoreDNS):** Stable networking over shifting Pod IPs and fixing broken Service wiring.
- **Module 08 (Ingress & NetworkPolicies):** Routing real HTTP traffic into the cluster and building a zero-trust firewall with Calico.
- **Module 09 (Helm & Kustomize):** Managing versioned releases and multi-environment overlays (`dev` vs `prod`).

> **Move to Act 4 when:** You can write a default-deny + selective allow NetworkPolicy without falling for the YAML dash trap, verify RBAC with `kubectl auth can-i`, and upgrade a Helm release or Kustomize overlay cleanly.

### Act 4 — Exam Simulation & Booking *(Module 10 → Exam Day)*
- **Run Module 10 (`10-mock-exam`)** with a strict **2-hour timer** and zero peeking. Run `./grade.sh` to see your score by domain.
- **Target:** Score **85%+** under 2 hours on Module 10 before activating your first official **Killer.sh** session (included free when you buy the CKAD exam).
- **Killer.sh Strategy:** Use Session 1 about a week before your exam—don't panic if it feels harder than Module 10 (Killer.sh is intentionally tougher than the real exam; 60–70% on attempt 1 is strong). Review every missed question during your 36-hour window, then run Session 2 two days before exam day to sharpen speed.

---

## Five Exam-Day Habits That Save 20 Minutes

1. **Always switch contexts first:** Every exam question gives you a `kubectl config use-context ...` command at the top. Run it every single time—solving a task perfectly in the wrong cluster scores zero.
2. **Double-check `-n <namespace>`:** Before hitting apply, glance at the namespace in the prompt.
3. **Time-box every question to ~6 minutes:** If a task starts eating your clock, flag it and move on. Collect every fast win first, then return calmly with spare time.
4. **Verify your own work live:** Never walk away after `kubectl apply` without checking `kubectl get pods` (is it actually `Running` and `Ready`?) or running a quick `curl`/`wget`/`auth can-i` test.
5. **Use `kubectl explain` before opening browser tabs:** The cluster itself knows its exact schema and answers in 0.1 seconds.
