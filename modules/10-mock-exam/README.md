# Module 10 — The 2-Hour CKAD Dress Rehearsal

> ⏱ **Estimated Duration:** **2h 00m** timed exam + **~45m** post-exam review

You've built **TaskPulse** piece by piece from a raw Linux Python script into a hardened, zero-trust, packaged Kubernetes application. Now it's time to find out how fast your hands and instincts move when the clock is ticking.

Treat this like the real exam—not a homework sheet. Set a strict **120-minute timer**, close your notes, and use only the tools you'll actually have on exam day (`kubectl explain`, `kubectl --help`, `kubernetes.io/docs`, and `helm.sh/docs`). Don't peek at `solution/` until *after* you run `./grade.sh`.

---

## How to Pace Yourself (Read Before Starting the Clock)

Before you start, read the **[CKAD Exam-Day Playbook](../../docs/exam-day-playbook.md)** if you haven't yet. A 2-hour exam with 16 tasks averages **7.5 minutes per question**, so your biggest enemy isn't forgetting a YAML field—it's getting stubbornly stuck on a single 4-point task for 25 minutes. Use the community-proven **Three-Pass Strategy**:

- **Pass 1 (Quick Wins):** Solve every task you immediately recognize in `< 3 min`; flag anything longer and keep moving.
- **Pass 2 (High-Weight Tasks):** Tackle your flagged 6–10 pt tasks using the **1-minute-per-point rule** (if you reach `2×` a task's point value in minutes without clear progress, flag it and move on).
- **Pass 3 (Hardest Remaining + Live Verification):** Finish tough tasks with your remaining time, then confirm every Pod is `Running`/`Ready`, every PVC is `Bound`, and every Service has endpoints.
- **Build the real exam reflex:** Even though our local lab uses one cluster, get in the habit of confirming your context (`kubectl config use-context kind-ckad-lab`) and double-checking `-n exam-qXX` before applying every single task!
- **Target:** Official passing score is **66%**, but hitting **85%+** under 2 hours here gives you real safety margin on exam day.

---

## Boot the Exam Environment

```bash
cd ~/ckad-lab/modules/10-mock-exam
./start-exam.sh
```

Start your 2-hour timer once `start-exam.sh` says **CKAD MOCK EXAM READY!**. When time is up (or you're done), run:

```bash
./grade.sh
```

---

## The 16 Exam Scenarios (100 Points Total)

### Domain 1 — Application Design & Build *(20 pts · target ~24 min)*

#### Q01 — Build, Export & Run a Custom Container Image *(6 pts | `exam-q01`)*
You've been handed a half-finished Dockerfile at `starter/q01/Dockerfile` alongside `starter/q01/server.py`. Finish the Dockerfile and build an image tagged **`ckad-exam-api:1.0`** where `APP_VERSION` defaults to **`exam-1.0`** and the container runs as non-root numeric UID **`1000`** (with `/data` writable by UID `1000`).

Export the image archive to **`/tmp/exam-q01-image.tar`**, load **`ckad-exam-api:1.0`** into the `ckad-lab` kind cluster, and launch a Pod named **`exam-api`** in namespace **`exam-q01`** (`imagePullPolicy: IfNotPresent`).

#### Q02 — Multi-Container Pod with Persistent Data *(8 pts | `exam-q02`)*
In namespace **`exam-q02`**, create a `PersistentVolumeClaim` named **`exam-data-pvc`** (`100Mi`, `ReadWriteOnce`). Then launch a Pod named **`pulse-combo`** with `pod.spec.securityContext.fsGroup: 1000` that wires three containers together:
1. **`seeder`** *(initContainer)* — image `taskpulse-worker:1.0` (`imagePullPolicy: IfNotPresent`), args `["--mode=seed", "--data-dir=/data"]`, mounting `exam-data-pvc` at `/data`.
2. **`api`** *(main container)* — image `taskpulse-api:1.0` (`imagePullPolicy: IfNotPresent`), env `DATA_DIR=/data` and `LOG_FILE=/var/log/pulse/app.log`, mounting `exam-data-pvc` at `/data` and an `emptyDir` volume (`logs`) at `/var/log/pulse`.
3. **`streamer`** *(sidecar container)* — image `busybox:1.36`, command `sh -c "touch /var/log/pulse/app.log && tail -f /var/log/pulse/app.log"`, mounting `logs` at `/var/log/pulse`.

#### Q03 — Scheduled Report CronJob + Manual Trigger *(6 pts | `exam-q03`)*
In namespace **`exam-q03`**, create a `CronJob` named **`nightly-report`** scheduled every 10 minutes (`*/10 * * * *`) using `taskpulse-worker:1.0` (`imagePullPolicy: IfNotPresent`) with args `["--mode=report"]`, `restartPolicy: OnFailure`, `successfulJobsHistoryLimit: 2`, `failedJobsHistoryLimit: 1`, and `concurrencyPolicy: Forbid`.

Don't wait 10 minutes to see if it works—immediately create a manual one-off `Job` from that CronJob named **`nightly-report-manual`** and verify it completes.

---

### Domain 2 — Application Deployment *(20 pts · target ~24 min)*

#### Q04 — Zero-Downtime Rolling Update *(6 pts | `exam-q04`)*
Deployment **`web-api`** is currently running 2 replicas of `taskpulse-api:1.0`. Update it so its strategy is **`RollingUpdate`** with **`maxSurge: 1`** and **`maxUnavailable: 0`**, scale it to **`3` replicas**, and roll its container image forward to **`taskpulse-api:2.0`**. Confirm all 3 Pods are `Ready` and rollout revision is `>= 2`.

#### Q05 — 80/20 Canary Traffic Split *(6 pts | `exam-q05`)*
Deployment **`shop-stable`** (4 replicas of `taskpulse-api:1.0`, labels `app=shop,track=stable`) is already serving traffic behind Service **`shop-svc`** (selector `app=shop`). Deploy a canary named **`shop-canary`** (`1` replica, `taskpulse-api:2.0`, `imagePullPolicy: IfNotPresent`, labels `app=shop,track=canary`) so `shop-svc` automatically distributes traffic 80/20 across **5 total ready endpoints**.

#### Q06 — Helm Release Upgrade *(4 pts | `exam-q06`)*
A Helm release named **`exam-app`** is already installed in **`exam-q06`** from the local chart at `starter/q06-chart`. Upgrade release **`exam-app`** to **`image.tag=2.0`** and **`replicaCount=2`**, verifying the release reaches revision `>= 2` and both Pods are `Ready`.

#### Q07 — Kustomize Production Overlay *(4 pts | `exam-q07`)*
Complete the unfinished Kustomize overlay at `starter/q07-kustomize/overlays/prod/kustomization.yaml` so it targets namespace **`exam-q07`**, applies **`namePrefix: prod-`**, scales `taskpulse-api` to **`2` replicas**, and overrides image `taskpulse-api` to tag **`2.0`**. Apply it with `kubectl apply -k` and verify `prod-taskpulse-api` has 2 ready replicas.

---

### Domain 3 — Application Observability & Maintenance *(15 pts · target ~18 min)*

#### Q08 — Add Readiness & Liveness Probes *(5 pts | `exam-q08`)*
Update existing Deployment **`probed-api`** to add:
- A **`readinessProbe`** making an HTTP GET to `/readyz` on port `8080` every `5` seconds.
- A **`livenessProbe`** making an HTTP GET to `/healthz` on port `8080` (`initialDelaySeconds: 5`, `periodSeconds: 10`).

Wait for the rollout to finish and confirm the Pod is `Ready`.

#### Q09 — Rescue Two Broken Pods *(5 pts | `exam-q09`)*
Two Pods in **`exam-q09`**—**`broken-cfg`** and **`broken-oom`**—are failing to stay up. Investigate both using `kubectl describe` and `kubectl logs --previous`, diagnose each root cause, and fix them (keeping their exact names in `exam-q09`) until both are `Running` and `Ready`.

#### Q10 — Upgrade a Legacy Manifest *(5 pts | `exam-q10`)*
Try applying `starter/q10-legacy-cronjob.yaml` and watch it fail because `batch/v1beta1` was removed. Migrate the manifest to the modern GA API (`batch/v1`) and apply it in **`exam-q10`** so CronJob **`audit-cron`** is created cleanly.

---

### Domain 4 — Application Environment, Configuration & Security *(25 pts · target ~30 min)*

#### Q11 — Wire ConfigMap & Secret into a Pod *(6 pts | `exam-q11`)*
In **`exam-q11`**:
- Create ConfigMap **`app-cfg`** with `APP_ENV=prod` and `message.txt="CKAD Exam Live"`.
- Create Secret **`app-sec`** (`Opaque`) with key `api-token` = `exam-secret-99`.
- Run Pod **`cfg-api`** (`taskpulse-api:1.0`, `imagePullPolicy: IfNotPresent`) injecting `APP_ENV` from `app-cfg`, `API_TOKEN` from `app-sec` (`api-token`), and mounting `app-cfg` at `/etc/taskpulse`. Confirm `GET /` shows `"CKAD Exam Live"` and `GET /secret-check` shows `"configured": true`.

#### Q12 — Least-Privilege RBAC *(7 pts | `exam-q12`)*
In **`exam-q12`**, create ServiceAccount **`monitor-sa`**, Role **`pod-list-role`** allowing **only** `get` and `list` on `pods` (core API group `""`), and RoleBinding **`monitor-binding`** linking them together. Launch Pod **`monitor-pod`** (`busybox:1.36`, `sleep 3600`) using `serviceAccountName: monitor-sa`, and double-check permissions with `kubectl auth can-i`.

#### Q13 — Hardened SecurityContext & ResourceQuota *(7 pts | `exam-q13`)*
In **`exam-q13`**, create ResourceQuota **`exam-quota`** capping `pods: "5"`, `requests.cpu: "500m"`, and `limits.memory: "512Mi"`. Then deploy Pod **`hardened-api`** (`taskpulse-api:2.0`, `imagePullPolicy: IfNotPresent`) with:
- Pod `securityContext`: `runAsNonRoot: true`, `runAsUser: 1000`
- Container `securityContext`: `allowPrivilegeEscalation: false`, `readOnlyRootFilesystem: true`, `capabilities.drop: ["ALL"]`
- Explicit requests (`50m` CPU, `64Mi` memory) and limits (`200m` CPU, `128Mi` memory)
- An `emptyDir` mounted at `/data`.

#### Q14 — Custom Resource Definition (CRD) *(5 pts | `exam-q14`)*
Discover the cluster's `AppRelease` custom resource (`appreleases.taskpulse.io`) with `kubectl api-resources` and `kubectl explain`, then create an `AppRelease` named **`exam-release`** in **`exam-q14`** with `appName: checkout`, `version: "3.1.0"`, `replicas: 2`, and `channel: canary`.

---

### Domain 5 — Services & Networking *(20 pts · target ~24 min)*

#### Q15 — Fix a Broken Service & Expose via Ingress *(10 pts | `exam-q15`)*
Deployment **`web-backend`** (`taskpulse-api:2.0`, labels `app=web,tier=backend`, port `8080`) has a broken Service named **`api-svc`**. Repair **`api-svc`** so port `80` cleanly reaches `web-backend:8080`.

Then create an `Ingress` named **`exam-ingress`** (`ingressClassName: traefik`) for host **`exam.taskpulse.local`**, routing path `/api` (`pathType: Prefix`) to `api-svc:80`. Test it live with `curl -H "Host: exam.taskpulse.local" http://127.0.0.1:8080/api`.

#### Q16 — Zero-Trust Calico NetworkPolicy *(10 pts | `exam-q16`)*
Namespace **`exam-q16`** contains `target-api` (`role=api`) behind `target-svc` (`80 -> 8080`), plus two clients: `allowed-client` (`access=allowed`) and `blocked-client` (`access=denied`). Lock it down with two NetworkPolicies:
1. **`default-deny-ingress`** denying all ingress to all Pods in `exam-q16`.
2. **`allow-api-ingress`** allowing ingress to `role=api` on **TCP port `8080`** **only** from Pods in `exam-q16` labeled `access=allowed`.

Test live from both clients before grading: `allowed-client` should get TaskPulse JSON; `blocked-client` should time out.

---

## After You Run `./grade.sh`

Look closely at the **domain breakdown** printed at the bottom of `./grade.sh`. Don't just read `solution/solution.md` and move on—for every question you missed (or took more than 10 minutes on), jump back to the matching module, redo that single concept cold tomorrow, and re-run Module 10 until you cruise past **85%** with time to spare!
