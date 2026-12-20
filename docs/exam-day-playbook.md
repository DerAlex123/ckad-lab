# CKAD Exam-Day Playbook (Distilled From 2025–2026 Community Feedback)

Most people who fail their first CKAD attempt don't fail because they don't understand Kubernetes—they fail because of **time management, PSI Secure Browser quirks, SSH/context slip-ups, or small verification misses**.

This playbook distills the highest-impact habits reported by recent (2025–2026) first-attempt CKAD passers so nothing surprises you on exam day.

> [!NOTE]
> **Vocabulary Box — Exam-Day Terms**
> - **PSI Secure Browser** — The locked-down proctoring app required by the Linux Foundation. It launches a remote Linux desktop (XFCE) in your browser window, monitors your webcam/mic, and blocks external monitors and personal browser bookmarks.
> - **Killer.sh** — The official CKAD exam simulator (you get **2 free 36-hour sessions** when you buy the exam). It uses the exact same remote desktop UI as the real test—and is intentionally harder than the real exam.
> - **Context (`kubectl config use-context`)** — Points `kubectl` at a specific Kubernetes cluster. The real exam has multiple clusters and often requires `ssh`ing into specific nodes.

---

## 1. The Three-Pass Time Strategy (Worth +20% on Your Score)

Multiple candidates report jumping from **~55% to ~90%** on mock exams *without learning any new Kubernetes* simply by stopping linear 1→16 solving.

Here is the exact **Three-Pass Strategy** and the **1-Minute-Per-Point Rule**:

1. **Pass 1 — Harvest Quick Wins (~25–35 min):**
   Read each question in order. If you immediately know how to solve it in **under 3 minutes** (e.g., scaling a Deployment, creating a ConfigMap, reading logs, checking `kubectl top`, fixing a 1-line label or deprecated `apiVersion`), solve it, verify it, and move on. Flag anything longer or unfamiliar and **do not linger**.
2. **Pass 2 — High-Weight Bread & Butter (~50–60 min):**
   Go back to your flagged questions worth **7%–10%** that you know how to do (multi-container Pods, NetworkPolicies, Ingress, Canary, RBAC, troubleshooting).
   - **The 1-Minute-Per-Point Budget:** Budget roughly **1 minute per percentage point** (a 4% question ≈ 4 min; an 8% question ≈ 8 min). If you hit **2×** that budget without a clear path, flag it and move on so one stubborn task never steals 3 easy ones.
3. **Pass 3 — Tough / Unfamiliar Tasks & Final Audit (Remaining Time):**
   Spend your leftover time calmly solving the hardest 1–2 tasks (e.g., writing a custom CRD or debugging a two-bug workload), knowing you've already locked in a passing score.

---

## 2. Surviving the PSI Remote Desktop (2026 Quirks)

The Linux Foundation exam runs inside a remote Linux desktop via **PSI Secure Browser**. Know these quirks *before* the clock starts:

- **Single monitor only:** Disconnect or disable secondary monitors before launching PSI, or the pre-check will block you. Clear your desk completely (ID ready, water only in a clear unlabelled glass/bottle).
- **Copy & Paste shortcuts:**
  - Inside the **Linux Terminal**: **`Ctrl + Shift + C`** / **`Ctrl + Shift + V`** (or right-click → Copy/Paste).
  - Inside **Firefox / other desktop apps**: standard **`Ctrl + C`** / **`Ctrl + V`**.
- **Two keyboard traps documented by Linux Foundation:**
  - The **`Insert` key is disabled** in the remote desktop—in `vim`, always press **`i`** to enter insert mode.
  - **`Ctrl + W` can close browser tabs**—use **`Ctrl + Alt + W`** inside the remote terminal instead.
- **Never reboot the `base` node:** Rebooting `base` breaks your exam session and does not reset the environment.
- **No personal bookmarks:** The remote Firefox starts blank. Memorize the two allowed URLs you'll actually need:
  - `https://kubernetes.io/docs`
  - `https://helm.sh/docs`
- **Use `Ctrl + F`, not scrolling:** Scrolling inside PSI can feel laggy. Search on `kubernetes.io/docs`, open the page, and jump straight to the YAML snippet with **`Ctrl + F`** (e.g., `kind: NetworkPolicy`, `kind: PersistentVolume`, `kind: Ingress`).

---

## 3. The 2026 SSH & Alias Reality Check

Older CKAD blogs tell you to paste 10 custom bash aliases in the first minute. Recent 2025–2026 exam takers warn of a key catch:

> **Many exam questions tell you to `ssh <node>` into a specific cluster machine.** When you SSH into another host, custom shell variables like `$do` or `$now` set on your `base` terminal **do not carry over**!

- **`k` for `kubectl` is usually already pre-configured** on the exam terminals—check with `alias k` first so you don't waste time re-defining it.
- **Always run the SSH & `kubectl config use-context` commands printed at the top of every question**, and glance at `hostname` (or your prompt) before creating files or manifests! Creating a file on the wrong node is one of the top zero-score mistakes reported in 2026.
- Don't over-rely on custom aliases you might forget to export after `ssh`—typing `--dry-run=client -o yaml` takes 2 seconds with tab completion anyway (or export `do='--dry-run=client -o yaml'` on the host if you're staying there for multiple tasks).

---

## 4. What to Memorize vs. What to Copy From Docs

Don't waste mental bandwidth memorizing 40-line NetworkPolicy boilerplate, and don't waste exam minutes Googling 3-line fields. Follow this community-tested split:

| Memorize (Fast From Muscle Memory) | Copy Boilerplate From `kubernetes.io/docs` (`Ctrl+F`) |
| :--- | :--- |
| Imperative generators: `k run`, `k create deploy/job/cronjob/cm/secret/sa/role/rolebinding/quota/ingress`, `k expose` | **`NetworkPolicy`** (complex `ingress`/`egress` nesting—search `Network Policies`, `Ctrl+F` `kind: NetworkPolicy`) |
| `env`, `envFrom`, `valueFrom` (`configMapKeyRef` / `secretKeyRef` / `fieldRef`) | **`PersistentVolume` / `PersistentVolumeClaim`** (`Ctrl+F` `kind: PersistentVolume`) |
| `resources.requests` & `resources.limits` | **`Ingress`** if multiple hosts/paths/TLS (`Ctrl+F` `kind: Ingress`) |
| `securityContext` (`runAsNonRoot`, `runAsUser`, `fsGroup`, `readOnlyRootFilesystem`, `allowPrivilegeEscalation`, `capabilities`) | **`CronJob` / `Job` advanced knobs** (`activeDeadlineSeconds`, `startingDeadlineSeconds`, cron schedule syntax) |
| `initContainers` & Native Sidecars (`restartPolicy: Always`) | **`CustomResourceDefinition` (CRD)** if ever asked to inspect/author schema |
| `readinessProbe` / `livenessProbe` / `startupProbe` (`httpGet`, `exec`, `tcpSocket`) | **`PodDisruptionBudget`** / **`HorizontalPodAutoscaler`** YAML if not using `k create pdb` / `k autoscale` |

---

## 5. The Top 10 Small Mistakes That Cost Easy CKAD Points

Every one of these came straight from 2025–2026 post-exam writeups:

1. **Wrong context or wrong SSH host:** Run the question's `ssh` and `kubectl config use-context` lines *first*, every single time.
2. **Wrong namespace:** Check `-n <namespace>` before applying AND before verifying.
3. **Not checking the final live state:** `kubectl apply` saying `configured` does **not** mean the Pod is `Running` and `Ready`, the PVC is `Bound`, or the Service has `EndpointSlices`! Always verify live state before moving on.
4. **Overwriting existing fields (especially `securityContext` or `Service` selectors):** When editing an existing Deployment or Service, **merge** your new field alongside existing labels/settings—never wipe out what was already there.
5. **Reading current logs instead of crashed logs:** When a container is in `CrashLoopBackOff`, check `kubectl logs <pod> -c <container> --previous`.
6. **Volume mount hiding existing container files:** Mounting an empty volume onto `/var/log` hides `/var/log/nginx` inside the image—check whether the prompt asks for a specific subdirectory or `subPath`.
7. **CronJob schedule off by one field:** `*/2 * * * *` = every 2 minutes; `* */2 * * *` = every minute of every 2nd hour! Field 1 is **minute**.
8. **Mixing up Service ports (`port` vs `targetPort` vs `nodePort`) — and NetworkPolicy port:** NetworkPolicies filter on the Pod's **`containerPort`** (post-DNAT), *not* the Service's `port`.
9. **Typos in names, tags, or values:** Copy exact names/tags from the prompt (or extract existing values with `-o jsonpath`) instead of retyping `1.27.3` by hand.
10. **Doing extra unrequested changes:** If a task says *"do not modify the existing Deployment's replicas"*, don't touch it—do *exactly* what is asked, nothing more.

---

## 6. How to Use Your Prep Time & Killer.sh

- **Keep a Mistake Notebook:** Every time a lab or mock task fails, jot down 3 lines: *(1) what broke, (2) why it broke, (3) how you verified the fix.* Reviewing your own mistake list in the final 3 days beats rereading any textbook.
- **The 15-Minute Rule during practice:** On mock exams or cold drills, if you're stuck for 15 minutes, read the solution, understand *why*, close it, and redo that task cold the next day.
- **How to calibrate Killer.sh:**
  - Activate **Session 1** about 7–10 days before your real exam. Treat it strictly as a 2-hour test—expect it to feel harder and denser than the real CKAD (60–70% on Killer.sh Attempt 1 is strong!).
  - Use the rest of the **36-hour window** to solve every skipped/missed task and save your review notes before the session expires.
  - Activate **Session 2** 2–3 days before exam day (or save it as backup if you prefer) to confirm your PSI shortcuts and pacing.
- **After you click Submit:** Official results arrive by email in **~24 hours** (sometimes up to 36 hours). Wait time says nothing about pass/fail—step away from your inbox and celebrate finishing!
