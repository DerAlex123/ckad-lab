# CKAD Hands-On Study Program — Build & Ship **TaskPulse**

Most Kubernetes study guides fail for one simple reason: they hand you a 200-line wall of YAML vocabulary and expect your brain to memorize it before you've ever felt *why* any of it exists.

This course does the opposite.

You are going to take a tiny real-world Python web application called **TaskPulse** (an HTTP API + a background worker) from raw source code on your Linux machine all the way to a hardened, self-healing, zero-trust, multi-environment Kubernetes deployment. Along the way—one small problem at a time—you will naturally cover **100% of the CNCF CKAD (v1.37) exam syllabus**.

---

## How Each Module Works (Learn With Guidance, Test on the Mock Exam)

You shouldn't have to guess syntax in the dark when you're seeing a technology for the first time. Every module (`00`–`09`) is built to teach you deeply and walk right alongside you:

1. **Vocabulary Boxes First:** Whenever new technical words, flags, or YAML fields appear, a `> [!NOTE]` Vocabulary Box explains them in plain English *before* you have to read a sentence using them.
2. **Real Theoretical Background:** Each section explains *how* Docker or Kubernetes actually works under the hood in clear, readable prose—no dry bullet-point dumps, and no hand-waving.
3. **Line-by-Line Worked Examples:** Before you touch TaskPulse, you see a complete, annotated example showing the exact syntax, structure, and *why* every single line is there.
4. **Guided Step-by-Step Labs + Live Observation:** Each mission walks you through what file to open, how to build it step by step, and how to watch the cluster react in real time, then `./verify.sh` checks your work automatically.
5. **Save the Real Unguided Challenge for Module 10:** Modules `00`–`09` build your foundation and confidence with generous handholding; **Module 10 (`10-mock-exam`)** is where the training wheels come off for a realistic 2-hour CKAD simulation.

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

## Your Journey Through TaskPulse *(~24 hours total, self-paced)*

Open the modules in order. Each one picks up the exact problem left behind by the previous one, and every **Part** inside each module shows its own minute estimate so you can fit study blocks into any schedule:

| Step | Module | Est. Time | The Story Question You'll Solve |
| :---: | :--- | :---: | :--- |
| **00** | **[Containers & Docker](modules/00-containers-and-docker/README.md)** | ~1h 45m | *"What even IS a container on Linux, and how do I package TaskPulse so it runs identically anywhere?"* |
| **01** | **[Pods & `kubectl` Speed](modules/01-pods-and-kubectl-speed/README.md)** | ~1h 30m | *"Why doesn't Kubernetes just run containers—what is a Pod, and how do I drive `kubectl` fast?"* |
| **02** | **[Config, Secrets & Storage](modules/02-config-secrets-storage/README.md)** | ~2h | *"How do I change settings, inject passwords, and keep user tasks from vanishing when a Pod dies?"* |
| **03** | **[Multi-Container & Batch](modules/03-multi-container-and-batch/README.md)** | ~2h 15m | *"How do helper containers cooperate inside one Pod, and how do I run one-off or scheduled jobs?"* |
| **04** | **[Deployments & Strategies](modules/04-deployments-and-strategies/README.md)** | ~2h 15m | *"How do I ship TaskPulse v2.0 with zero downtime—or route 20% of users to a canary first?"* |
| **05** | **[Observability & Debugging](modules/05-observability-and-debug/README.md)** | ~2h 30m | *"How does Kubernetes know my app is frozen, and how do I rescue a broken workload in 2 minutes?"* |
| **06** | **[Security, RBAC, Quotas & CRDs](modules/06-security-rbac-and-quotas/README.md)** | ~2h 45m | *"How do I lock down permissions, prevent noisy neighbors, steer Pods to nodes, and use custom APIs?"* |
| **07** | **[Services & CoreDNS](modules/07-services-and-dns/README.md)** | ~2h | *"Pod IPs change every time a Pod restarts—how do apps reliably find and call each other?"* |
| **08** | **[Ingress & NetworkPolicies](modules/08-ingress-and-networkpolicy/README.md)** | ~2h 15m | *"How do outside users reach `/api` cleanly while rogue Pods inside the cluster get blocked cold?"* |
| **09** | **[Helm & Kustomize](modules/09-helm-and-kustomize/README.md)** | ~2h | *"How do real teams package an app once and deploy it cleanly to both `dev` and `prod`?"* |
| **10** | **[Timed CKAD Mock Exam](modules/10-mock-exam/README.md)** | 2h + 45m | *"Can I solve 16 real exam scenarios across all 5 domains under a strict 2-hour clock?"* |

---

## Companion Guides (Keep These Bookmarked)

- **[Plain-English Docker & Kubernetes Dictionary](docs/glossary.md)** — Quick lookup whenever a term from an earlier module slips your mind (every module also has inline **Vocabulary Boxes** right where new terms first appear).
- **[CKAD Exam-Day Playbook](docs/exam-day-playbook.md)** — Distilled 2025–2026 community best practices: Three-Pass time strategy, PSI Secure Browser quirks, SSH/context traps, and what to memorize vs. copy from docs.
- **[How to Study & Pass CKAD](docs/study-plan.md)** — How to pace yourself, keep a Mistake Notebook, and know when you're truly ready to book the exam.
- **[`kubectl` Exam Speed Cheatsheet](docs/kubectl-exam-cheatsheet.md)** — Imperative generators, `vim` YAML survival shortcuts, `kubectl explain`, and diagnostic one-liners.
- **[API Deprecations Field Guide](docs/api-deprecations-guide.md)** — Why old YAML breaks on modern clusters and the 60-second recipe to fix it.
