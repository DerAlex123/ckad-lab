# CKAD Hands-On Study Program — Build & Ship **TaskPulse**

Most Kubernetes study guides fail for one simple reason: they hand you a 200-line wall of YAML vocabulary and expect your brain to memorize it before you've ever felt *why* any of it exists.

This course does the opposite.

You are going to take a tiny real-world Python web application called **TaskPulse** (an HTTP API + a background worker) from raw source code on your Linux machine all the way to a hardened, self-healing, zero-trust, multi-environment Kubernetes deployment. Along the way—one small problem at a time—you will naturally cover **100% of the CNCF CKAD (v1.37) exam syllabus**.

---

## How Each Module Works (The 4-Step Retention Loop)

Every module is broken into **short, 3-minute story chunks** paired immediately with a hands-on mission—no massive upfront theory dumps, and **no mindless copy-pasting**:

1. **Feel the Problem First:** Each part starts with something concrete breaking or missing in TaskPulse (e.g., *"Your Pod crashed and lost all its tasks"*), paired with a plain-English mental model you can actually picture.
2. **Predict Before You Run:** You'll be asked to guess what Kubernetes will do *before* you apply a change. Getting surprised by a prediction is one of the fastest ways human brains lock in a concept.
3. **Build Without Copy-Paste:** You write or generate the manifests yourself using `kubectl explain` and `--dry-run=client -o yaml`. Collapsible hints nudge your thinking without spoiling the answer.
4. **Watch It Work, Then Auto-Grade:** Every mission tells you how to inspect what Kubernetes is doing under the hood (`describe`, `events`, `logs`, live HTTP/DNS calls). When finished, run `./verify.sh` to grade your live cluster—and only *then* peek at `solution/` to compare.

---

## Getting Started (5 Minutes on Your Machine)

Make sure Docker is running on your local Linux or macOS computer, then run:

```bash
cd ckad-lab

# 1. Install kubectl, kind, helm, and kustomize (skips anything already installed)
./cluster/setup-tools.sh

# 2. Boot a real 3-node Kubernetes cluster inside Docker
#    (includes Calico for real NetworkPolicies, Traefik Ingress, Metrics Server, and a sample CRD)
./cluster/bootstrap-cluster.sh

# 3. Confirm every piece of the cluster is alive
./cluster/check-cluster.sh
```

Want to see which modules you've already conquered? Run `./scripts/check-progress.sh` anytime. Need a clean slate? Run `./cluster/teardown-cluster.sh && ./cluster/bootstrap-cluster.sh`.

---

## Your Journey Through TaskPulse

Open the modules in order. Each one picks up the exact problem left behind by the previous one:

| Step | Module | The Story Question You'll Solve |
| :---: | :--- | :--- |
| **00** | **[Containers & Docker](modules/00-containers-and-docker/README.md)** | *"What even IS a container on Linux, and how do I package TaskPulse so it runs identically anywhere?"* |
| **01** | **[Pods & `kubectl` Speed](modules/01-pods-and-kubectl-speed/README.md)** | *"Why doesn't Kubernetes just run containers—what is a Pod, and how do I drive `kubectl` fast?"* |
| **02** | **[Config, Secrets & Storage](modules/02-config-secrets-storage/README.md)** | *"How do I change settings, inject passwords, and keep user tasks from vanishing when a Pod dies?"* |
| **03** | **[Multi-Container & Batch](modules/03-multi-container-and-batch/README.md)** | *"How do helper containers cooperate inside one Pod, and how do I run one-off or scheduled jobs?"* |
| **04** | **[Deployments & Strategies](modules/04-deployments-and-strategies/README.md)** | *"How do I ship TaskPulse v2.0 with zero downtime—or route 20% of users to a canary first?"* |
| **05** | **[Observability & Debugging](modules/05-observability-and-debug/README.md)** | *"How does Kubernetes know my app is frozen, and how do I rescue a broken workload in 2 minutes?"* |
| **06** | **[Security, RBAC, Quotas & CRDs](modules/06-security-rbac-and-quotas/README.md)** | *"How do I lock down permissions, prevent noisy neighbors, steer Pods to nodes, and use custom APIs?"* |
| **07** | **[Services & CoreDNS](modules/07-services-and-dns/README.md)** | *"Pod IPs change every time a Pod restarts—how do apps reliably find and call each other?"* |
| **08** | **[Ingress & NetworkPolicies](modules/08-ingress-and-networkpolicy/README.md)** | *"How do outside users reach `/api` cleanly while rogue Pods inside the cluster get blocked cold?"* |
| **09** | **[Helm & Kustomize](modules/09-helm-and-kustomize/README.md)** | *"How do real teams package an app once and deploy it cleanly to both `dev` and `prod`?"* |
| **10** | **[Timed CKAD Mock Exam](modules/10-mock-exam/README.md)** | *"Can I solve 16 real exam scenarios across all 5 domains under a strict 2-hour clock?"* |

---

## Companion Guides (Keep These Bookmarked)

- **[Plain-English Docker & Kubernetes Dictionary](docs/glossary.md)** — Quick lookup whenever a term from an earlier module slips your mind (every module also has inline **Vocabulary Boxes** right where new terms first appear).
- **[How to Study & Pass CKAD](docs/study-plan.md)** — How to pace yourself, avoid forgetting yesterday's module, and know when you're truly ready to book the exam.
- **[`kubectl` Exam Speed Cheatsheet](docs/kubectl-exam-cheatsheet.md)** — The terminal habits that turn a stressful 2-hour exam into a calm one.
- **[API Deprecations Field Guide](docs/api-deprecations-guide.md)** — Why old YAML breaks on modern clusters and the 60-second recipe to fix it.
