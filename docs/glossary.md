# Plain-English Docker & Kubernetes Dictionary

Forgot what a term from an earlier module meant? Look it up here in 5 seconds—no textbook jargon.

---

## Containers & Docker *(Module 00)*

- **Container** — A normal Linux process isolated from the rest of the machine using kernel namespaces (what it can see) and cgroups (how much CPU/RAM it can use). Not a virtual machine.
- **Image (OCI Image)** — A read-only blueprint/snapshot containing your app code, runtime (like Python), and default startup settings. You create running *containers* from an *image*.
- **OCI (Open Container Initiative)** — The open industry standard format for container images and runtimes so an image built with Docker runs seamlessly inside Kubernetes (`containerd`/`CRI-O`).
- **`Dockerfile`** — A plain-text recipe file that tells Docker step-by-step how to assemble an image.
- **Build Context** — The local folder you pass to `docker build` (e.g., `../../app/api`). Instructions like `COPY` can only see files inside this folder.
- **Layer** — A cached filesystem snapshot created by each `RUN`/`COPY` line in a `Dockerfile`. Unchanged layers are reused to make rebuilds near-instant.
- **`FROM`** — Dockerfile instruction picking the starting base image (e.g., `python:3.12-alpine`).
- **`ARG` (Build Argument)** — A temporary variable that exists *only while building* an image (`docker build --build-arg KEY=VAL`). Vanishes once the build finishes.
- **`ENV` (Environment Variable)** — A permanent key-value setting baked into the image so your running app can read it at runtime.
- **`WORKDIR`** — Sets the current working directory inside the image (like `cd`, creating the folder if needed).
- **`RUN`** — Executes a shell command *during image build* and saves the result as a new layer.
- **`COPY`** — Copies files from your local build context into the image filesystem.
- **`USER`** — Sets which Linux user (preferably a numeric **UID** like `1000`) runs the container process.
- **`EXPOSE`** — Documentation metadata noting which network port the app listens on (does *not* publish the port by itself).
- **`ENTRYPOINT` vs. `CMD`** — `ENTRYPOINT` is the fixed program that always runs; `CMD` supplies default flags/arguments to it (which you can override when starting the container).
- **`SIGTERM` / `SIGKILL`** — Linux process signals. `SIGTERM` politely asks a process to shut down cleanly; `SIGKILL` immediately terminates it after the grace period expires.
- **`kind` (Kubernetes in Docker)** — A tool that runs entire Kubernetes cluster nodes as Docker containers on your machine for fast local practice.
- **`Podman`** — A daemonless, rootless OCI container engine with a Docker-compatible CLI (`podman build`, `podman run`, `podman save`), commonly used alongside or instead of Docker in modern Linux and CKAD exam environments.
- **`oci-archive` vs. `docker-archive`** — Two container image tarball formats written by `podman save --format ...`: `oci-archive` uses the open OCI Image Layout (`oci-layout`, `index.json`), while `docker-archive` uses the classic Docker `manifest.json` layout (Podman's default).

---

## Core Kubernetes Objects *(Modules 01–03)*

- **Manifest (YAML)** — A declarative text file describing the *desired state* you want Kubernetes to maintain.
- **Imperative vs. Declarative** — *Imperative* tells Kubernetes an action (`kubectl run ...`); *Declarative* hands Kubernetes a YAML blueprint (`kubectl apply -f ...`) and lets it reconcile the cluster to match.
- **`--dry-run=client -o yaml`** — Tells `kubectl` to print the generated YAML locally without sending it to the cluster. Essential for CKAD exam speed.
- **Pod** — The smallest deployable unit in Kubernetes. Wraps one or more tightly coupled containers that share one IP address, port space, and optional shared volumes.
- **Namespace** — A virtual folder inside a cluster that isolates resource names, quotas, and permissions (e.g., `ckad-m01`, `kube-system`).
- **Label & Selector** — Key-value tags (`app=taskpulse`) attached to objects so controllers and Services can find and group them using *selectors*.
- **Annotation** — Non-identifying metadata attached to an object (notes, change causes, tool settings) that selectors do *not* filter on.
- **`imagePullPolicy`** — Controls when `kubelet` tries to download an image (`Always`, `IfNotPresent`, `Never`). Use `IfNotPresent` for locally loaded `kind` images.
- **ConfigMap** — Stores non-sensitive configuration data (env vars or config files) separately from your container image.
- **Secret** — Stores sensitive values (tokens, passwords, TLS certs). Stored as Base64-encoded strings in YAML (*not* encrypted by default—protect with RBAC).
- **Volume (`emptyDir`)** — Temporary storage directory attached to a Pod; shared across containers inside that Pod and erased when the Pod is deleted.
- **PV / PVC / `StorageClass`** — A **PersistentVolume (PV)** is a piece of durable storage; a **PersistentVolumeClaim (PVC)** is a Pod's request for storage; a **StorageClass** provisions PVs dynamically on demand.
- **`WaitForFirstConsumer`** — StorageClass mode that delays creating/binding a PV until a Pod actually mounts the PVC, ensuring the disk is created on the same node/zone as the Pod.
- **`fsGroup`** — Pod-level setting that makes Kubernetes automatically give a mounted volume group ownership (e.g., GID `1000`) so non-root containers can write to it.
- **`initContainer`** — A helper container that runs *before* main app containers start and must finish cleanly (`exit 0`) first.
- **Sidecar Container** — A helper container running *alongside* the main container in the same Pod (e.g., shipping logs from a shared `emptyDir`).
- **DaemonSet** — Ensures one copy of a Pod runs on every worker node (used for node-level agents like log collectors or CNI plugins).
- **Job / CronJob** — A **Job** runs one or more Pods to completion (`Succeeded`); a **CronJob** spawns Jobs automatically on a recurring cron schedule.
- **`activeDeadlineSeconds` / `startingDeadlineSeconds`** — Job/CronJob safety timeouts: `activeDeadlineSeconds` (Job level) kills runaway Job Pods after a hard wall-clock limit; `startingDeadlineSeconds` (CronJob level) caps how late a missed scheduled run may still start before being skipped.
- **Downward API** — A built-in Kubernetes mechanism that exposes a Pod's own metadata (name, namespace, Pod IP, labels) or container resource limits to containers as environment variables (`valueFrom.fieldRef` / `resourceFieldRef`) or mounted files—no Kubernetes API call needed.
- **Projected Volume** — A single volume (`projected:`) that combines multiple read-only sources (Secrets, ConfigMaps, Downward API fields, and ServiceAccount tokens) into one shared mount directory inside a container.
- **`subPath`** — A `volumeMounts[]` field that mounts one specific file or subfolder from a volume without hiding pre-existing files in the target container directory (disables automatic ConfigMap/Secret live updates).

---

## Rollouts, Health & Debugging *(Modules 04–05)*

- **ReplicaSet** — A controller that keeps *N* identical Pods running at all times. Normally managed automatically by a `Deployment`.
- **Deployment** — Manages versioned ReplicaSets to roll out new app versions safely (`RollingUpdate` or `Recreate`) and roll back (`kubectl rollout undo`).
- **`maxSurge` / `maxUnavailable`** — RollingUpdate speed/safety knobs: how many *extra* Pods may exist during an upgrade (`maxSurge`) and how many may be *offline* (`maxUnavailable`).
- **Blue/Green Deployment** — Running old (`blue`) and new (`green`) versions side by side and flipping a Service's label selector for an instant cutover/rollback.
- **Canary Deployment** — Routing a small slice of live traffic (e.g., 1 of 5 Pods = 20%) to a new version before rolling it out to everyone.
- **`startupProbe`** — Checks whether a slow-starting app has finished booting (pauses readiness/liveness checks until it passes).
- **`readinessProbe`** — Checks whether a Pod is ready to receive traffic. Failing it removes the Pod from Service `EndpointSlices` *without* restarting it.
- **`livenessProbe`** — Checks whether a container is alive or deadlocked. Failing it tells `kubelet` to **restart** the container.
- **`CrashLoopBackOff`** — Not an error itself—it means the container keeps starting and crashing, so `kubelet` waits longer between restart attempts. Check `kubectl logs --previous`.
- **`ImagePullBackOff`** — `kubelet` couldn't download the container image (typo in name/tag, private registry auth, or missing `imagePullPolicy: IfNotPresent` in `kind`).
- **`OOMKilled` (Exit Code 137)** — The Linux kernel killed the container because it exceeded its `resources.limits.memory` cap.
- **API Deprecation** — Older Kubernetes API versions (like `batch/v1beta1`) get retired after a stable GA version (`batch/v1`) replaces them.
- **HPA (`HorizontalPodAutoscaler`)** — A controller that automatically scales a Deployment's `replicas` up or down (between `minReplicas` and `maxReplicas`) based on live metrics like CPU or memory utilization.
- **`PodDisruptionBudget` (PDB)** — A safety guardrail (`minAvailable` or `maxUnavailable`) limiting how many Pods of an app may be evicted simultaneously during voluntary maintenance like node drains or upgrades.

---

## Security, Governance & Extensions *(Module 06)*

- **ServiceAccount** — An identity for *Pods/processes* (not human users) when talking to `kube-apiserver`.
- **RBAC (`Role` / `RoleBinding`)** — Role-Based Access Control. A **Role** lists allowed actions (`verbs` on `resources`); a **RoleBinding** attaches that Role to a user or ServiceAccount.
- **Admission Control** — Gatekeepers inside `kube-apiserver` that validate or mutate objects *after* RBAC passes and *before* saving to `etcd`.
- **`requests` vs. `limits`** — `requests` are guaranteed resources used by `kube-scheduler` to pick a node; `limits` are hard runtime ceilings enforced by Linux cgroups.
- **QoS Class** — Quality of Service (`Guaranteed`, `Burstable`, `BestEffort`) automatically assigned from your `requests`/`limits`, deciding which Pods get evicted first when a node runs out of memory.
- **`LimitRange` vs. `ResourceQuota`** — `LimitRange` sets default/min/max sizes per *individual container*; `ResourceQuota` caps the *total sum* of resources across an entire namespace.
- **`SecurityContext`** — Pod or container security settings (`runAsNonRoot`, `runAsUser`, `readOnlyRootFilesystem`, `allowPrivilegeEscalation`, dropping Linux `capabilities`).
- **Linux Capabilities** — Fine-grained slices of `root` power (like binding port 80 or changing network routes). Best practice: `drop: ["ALL"]`.
- **Pod Security Standards (PSS)** — Built-in Kubernetes security profiles (**`privileged`**, **`baseline`**, **`restricted`**) enforced per namespace via labels (such as `pod-security.kubernetes.io/enforce: restricted`); replaced the removed `PodSecurityPolicy` API.
- **`nodeAffinity` vs. Taints/Tolerations** — `nodeAffinity` *attracts* Pods onto labeled nodes; a **Taint** *repels* Pods from a node unless the Pod carries a matching **Toleration**.
- **CRD (Custom Resource Definition)** — An extension that teaches Kubernetes a brand-new API resource type (like `AppRelease`) so `kubectl` can store and manage it natively.

---

## Networking & Packaging *(Modules 07–09)*

- **Service (`ClusterIP`, `NodePort`, `Headless`)** — Gives shifting Pod IPs a stable virtual IP and DNS name. `ClusterIP` is internal-only; `NodePort` opens a static port (`30000–32767`) on every node; **Headless** (`clusterIP: None`) returns Pod IPs directly via DNS.
- **EndpointSlice** — The live list of healthy backend Pod IPs wired to a Service (automatically updated by `readinessProbe`).
- **CoreDNS & FQDN** — The cluster's built-in DNS server. Every Service gets a Fully Qualified Domain Name: `<service>.<namespace>.svc.cluster.local`.
- **Layer 4 (L4) vs. Layer 7 (L7)** — L4 routes raw TCP/UDP by IP + port (`Service`); L7 inspects HTTP Host headers and URL paths (`Ingress`).
- **Ingress & `IngressClass`** — L7 HTTP/HTTPS routing rules reconciled by an Ingress Controller (like **Traefik** in our cluster).
- **CNI (Container Network Interface)** — The network plugin (like **Calico**) that gives Pods IPs and enforces firewall rules.
- **NetworkPolicy** — A namespaced Pod firewall. Pods start wide open; once selected by a policy for `Ingress` or `Egress`, only explicitly listed traffic is allowed.
- **`ipBlock` / CIDR** — A `NetworkPolicy` peer selector that allows traffic to or from external IP ranges in **CIDR** notation (e.g., `10.20.0.0/16`), optionally carving out narrower excluded sub-ranges with **`except:`**.
- **`conntrack`** — Linux kernel connection tracker that automatically allows return/reply packets for already-permitted connections.
- **Helm (Chart, Values, Release)** — Kubernetes package manager. A **Chart** is the template bundle, `values.yaml` supplies settings, and a **Release** is one versioned installation you can upgrade or roll back.
- **Kustomize (`base` & `overlays`)** — Built-in `kubectl` tool (`kubectl apply -k`) that customizes plain YAML for different environments (`dev`, `prod`) by layering patches over a shared `base/` without template syntax.
