# Module 07 — Services, EndpointSlices & CoreDNS

> ⏱ **Estimated Duration:** ~2h *(reading + hands-on lab + verification)*
>
> *CKAD Focus: Services & Networking (20% of the exam) — Services, EndpointSlices, CoreDNS, and live troubleshooting.*
> *Need a refresher on an earlier term? Check the [Plain-English Glossary](../../docs/glossary.md).*

---

## The Problem Today *(~5 min)*

In Module 06, you locked down TaskPulse with RBAC, security contexts, and resource guardrails. The app is safe and healthy—except nobody else in the cluster can reliably find it.

Right now, two `taskpulse-api` Pods are running in namespace `ckad-m07`, each with a temporary IP address like `192.168.1.14`. The moment a Deployment rolls out or a Pod crashes and gets replaced, that IP vanishes and a brand-new IP takes its place. Meanwhile, another team's client Pod (`dns-client`) sits in a completely different namespace (`ckad-m07-client`) waiting to call your API—and two existing Services in `ckad-m07` are mysteriously broken.

Today you'll learn **how Kubernetes networking and DNS actually work under the hood**, give TaskPulse three kinds of stable addresses (`ClusterIP`, `NodePort`, and Headless), rescue those two broken Services using a repeatable Linux-style debugging workflow, and prove cross-namespace CoreDNS resolution live.

### First: Set the Stage

Run the setup script to spin up `ckad-m07` (`taskpulse-api` with 2 replicas + two intentionally broken Services) and `ckad-m07-client` (`dns-client`):

```bash
cd ~/ckad-lab/modules/07-services-and-dns
./setup.sh
```

Take a look at what just landed in your cluster:

```bash
kubectl -n ckad-m07 get deploy,pods,svc,endpointslices -o wide --show-labels
kubectl -n ckad-m07-client get pods -o wide
```

Look closely at the `IP` column of your two `taskpulse-api` Pods (for example, `192.168.x.y`). Those are real, routable cluster IPs assigned by our CNI plugin (**Calico**) — and in a moment you'll see why you should never hardcode them.

*(Partial YAML skeletons with `# TODO` comments also live in `starter/` if you like editing existing files, and this guide will walk you through every mission step by step.)*

---

## Part 1: The Receptionist With a Live Desk Roster (`ClusterIP` + `EndpointSlices`) *(~30 min)*

> [!NOTE]
> **Vocabulary Box — New Terms Here**
> - **CNI (Container Network Interface — Calico)** — The cluster networking plugin that gives every Pod its own unique IP address on a flat cluster network so Pods can route packets to each other across nodes.
> - **Ephemeral Pod IP** — A temporary IP address assigned to a Pod by the CNI; it vanishes permanently the moment the Pod crashes, gets deleted, or is replaced during a Deployment rollout.
> - **`Service`** — A stable virtual IP and DNS name that automatically forwards traffic to whichever healthy Pods currently match its `spec.selector` labels.
> - **`ClusterIP`** — The default `Service` type: a virtual IP reachable only *inside* the cluster (never exposed directly to the outside internet).
> - **`port` vs. `targetPort` vs. `containerPort`** — `port` is the door callers dial on the **Service** (`80`); `targetPort` is the port the Service forwards packets to (`8080`); `containerPort` is the port your application process actually listens on inside the **container** (`8080`).
> - **`kube-proxy`** — A background network agent running on every Linux node that watches `Services` and `EndpointSlices` and programs Linux kernel **DNAT** (`iptables` / `nftables`) rules so packets headed for a Service IP land directly on a healthy Pod IP.
> - **DNAT (Destination Network Address Translation)** — Rewriting the destination IP address and port number of a network packet in the Linux kernel while it is in flight.
> - **`EndpointSlice`** — The live backing roster of Pod IPs and readiness states wired to a Service (automatically updated whenever Pods start, stop, or flip their `readinessProbe`).

### How It Works Under the Hood

If you know Linux networking, Kubernetes Services will click immediately once you see what is actually happening in the kernel.

1. **Every Pod gets a flat cluster IP—that disappears on restart.**
   When Kubernetes schedules a Pod onto a node, our CNI plugin (**Calico**) creates a virtual ethernet pair (`veth`) for the Pod's network namespace and assigns it an IP (like `192.168.14.23`). Every Pod in the cluster can reach every other Pod's IP directly—no NAT required. The catch is that Pods are **mortal**: when a Deployment scales, updates, or self-heals a crashed Pod, the old Pod and its IP disappear and a new Pod arrives with a completely different IP. Hardcoding Pod IPs in client apps would break on every deploy.

2. **A `Service` is a permanent office phone number with a virtual receptionist.**
   Think of a Kubernetes `Service` as a **permanent office phone number**. Callers never memorize employees' shifting personal cell numbers (Pod IPs)—they dial one stable number (the Service's virtual `ClusterIP`, such as `10.96.42.18`, or its DNS name), and Kubernetes routes the call to whichever employee is currently on duty.

3. **Wait—is there a "Service container" running somewhere?**
   **No!** A `ClusterIP` is a *virtual* IP address—you will never see it on `ip addr` or attached to a proxy container. Instead, a lightweight daemon called **`kube-proxy`** runs on every single Linux node in the cluster. `kube-proxy` watches the Kubernetes API server for `Service` and `EndpointSlice` objects and translates them straight into Linux kernel **`iptables` (or `nftables`) DNAT rules**.
   - When a client Pod sends a TCP packet to `10.96.42.18:80`, the Linux kernel on the client's node intercepts that packet *before it even leaves the node*.
   - The kernel picks one Ready Pod IP from the Service's `EndpointSlice` (distributing connections evenly across replicas) and rewrites the packet's destination IP and port on the fly from `10.96.42.18:80` → `192.168.14.23:8080`.
   - When the Pod replies, Linux's connection tracker (`conntrack`) automatically rewrites the source IP back to `10.96.42.18:80` so the client sees a clean, normal TCP reply.

4. **How `EndpointSlice` keeps the desk roster live.**
   How does `kube-proxy` know *which* Pod IPs belong behind `taskpulse-api-svc`? Through a separate object called an **`EndpointSlice`**. Kubernetes continuously compares the Service's `spec.selector` against every Pod's labels in that namespace.
   - Matching Pod passes its `readinessProbe` → added to the `EndpointSlice` with `ready: true` → `kube-proxy` includes it in DNAT rules.
   - Matching Pod fails its `readinessProbe` or starts terminating → marked `ready: false` → `kube-proxy` drops it immediately so zero traffic hits an unhealthy Pod.
   *(Why `EndpointSlice` instead of the older `Endpoints` object? One giant `Endpoints` list containing thousands of Pod IPs had to be re-sent in full to every node on every single Pod change, choking `etcd`. Modern Kubernetes shards Pod IPs into `EndpointSlices` of up to 100 entries each.)*

5. **The Three Ports — Keep Them Straight!**
   One of the most common beginner mistakes is mixing up `port`, `targetPort`, and `containerPort`. Trace a single HTTP request from caller to Python app:

| Field | Lives On | Meaning | Example |
| :--- | :--- | :--- | :--- |
| **`port`** | `Service` (`spec.ports[].port`) | The virtual port callers dial on the Service (`http://taskpulse-api-svc:80`). | `80` |
| **`targetPort`** | `Service` (`spec.ports[].targetPort`) | The port `kube-proxy` rewrites the packet to when forwarding to the Pod. Can be a number (`8080`) or the container's named port (`http`). | `8080` |
| **`containerPort`** | `Pod` / `Deployment` (`containers[].ports[].containerPort`) | The port your app process actually `bind()`s and listens on inside the container (`0.0.0.0:8080`). | `8080` |

```mermaid
flowchart LR
    Client["dns-client Pod<br/>(ckad-m07-client)"] -->|"1. DNS query:<br/>taskpulse-api-svc.ckad-m07..."| CoreDNS["CoreDNS<br/>(10.96.0.10)"]
    CoreDNS -->|"2. Returns ClusterIP<br/>10.96.x.y"| Client
    Client -->|"3. TCP packet to<br/>10.96.x.y :80 (port)"| KubeProxy["Node Linux Kernel<br/>(kube-proxy DNAT)"]
    KubeProxy -->|"4a. Rewrites to Pod A :8080<br/>(targetPort -> containerPort)"| PodA["taskpulse-api Pod A<br/>app=taskpulse, tier=api<br/>Ready: true"]
    KubeProxy -->|"4b. Rewrites to Pod B :8080<br/>(targetPort -> containerPort)"| PodB["taskpulse-api Pod B<br/>app=taskpulse, tier=api<br/>Ready: true"]
    PodC["Unready Pod<br/>readinessProbe failing"] -.->|"Crossed off EndpointSlice"| KubeProxy
```

---

### Worked Example — Anatomy of a `ClusterIP` Service

Before we create TaskPulse's Service, study this complete worked example for a fictional **`billing-api`** Deployment (whose Pods carry labels `app: billing` and `tier: backend` and listen on container port `5000`):

```yaml
apiVersion: v1                   # <-- Core API group (Services have always lived in v1)
kind: Service                    # <-- Resource type
metadata:
  name: billing-api-svc          # <-- Becomes the Service's DNS name inside namespace 'finance'
  namespace: finance             # <-- Must be in the SAME namespace as the Pods it selects!
spec:
  type: ClusterIP                # <-- Default type: internal virtual IP only
  selector:                      # <-- ALL key-value pairs here must match a Pod's labels (logical AND)
    app: billing                 # <-- Matches Pod label app=billing
    tier: backend                # <-- AND matches Pod label tier=backend
  ports:                         # <-- List of port mappings (a Service can expose multiple ports)
    - name: http                 # <-- Optional label for this port entry (required if >1 port)
      protocol: TCP              # <-- TCP (default), UDP, or SCTP
      port: 80                   # <-- Port callers connect to on the Service (billing-api-svc:80)
      targetPort: 5000           # <-- Port the container is actually listening on inside the Pod
```

**Fast CLI generator (great for CKAD speed):**
Instead of typing all 16 lines by hand, you can ask `kubectl expose` to read a Deployment's labels automatically and print a clean YAML draft without creating anything yet (`--dry-run=client -o yaml`):

```bash
kubectl -n finance expose deployment billing-api \
  --name=billing-api-svc \
  --port=80 \
  --target-port=5000 \
  --dry-run=client -o yaml > billing-api-svc.yaml
```

Then inspect `billing-api-svc.yaml` and apply it with `kubectl apply -f billing-api-svc.yaml`.

---

### Mission 1 — Give TaskPulse a Stable Internal Number (`taskpulse-api-svc`)

**Goal:** Create a `ClusterIP` Service in namespace `ckad-m07` named `taskpulse-api-svc` that routes Service port `80` → container port `8080` across all Pods matching `app=taskpulse` and `tier=api`.

#### Step 1: Confirm the Exact Pod Labels and Container Port
Never guess labels or ports—always verify them straight from the live cluster first:

```bash
kubectl -n ckad-m07 get pods --show-labels
kubectl -n ckad-m07 get deploy taskpulse-api -o jsonpath='{.spec.template.spec.containers[0].ports}{"\n"}'
```

Expected output:
```text
NAME                             READY   STATUS    RESTARTS   AGE   LABELS
taskpulse-api-xxxxxxxxxx-aaaaa   1/1     Running   0          1m    app=taskpulse,pod-template-hash=...,tier=api
taskpulse-api-xxxxxxxxxx-bbbbb   1/1     Running   0          1m    app=taskpulse,pod-template-hash=...,tier=api

[{"containerPort":8080,"name":"http","protocol":"TCP"}]
```

Notice the two stable labels on both Pods: `app=taskpulse` and `tier=api` (ignore `pod-template-hash`, which changes on every rollout), and the container listens on `containerPort: 8080`.

#### Step 2: Generate and Inspect the Service Manifest
Use `kubectl expose` with `--dry-run=client -o yaml` to generate `taskpulse-api-svc.yaml` right inside `~/ckad-lab/modules/07-services-and-dns`:

```bash
kubectl -n ckad-m07 expose deployment taskpulse-api \
  --name=taskpulse-api-svc \
  --port=80 \
  --target-port=8080 \
  --dry-run=client -o yaml > taskpulse-api-svc.yaml

cat taskpulse-api-svc.yaml
```

*(Prefer writing YAML from a skeleton instead? You can also fill in the Task 1 block of `starter/services-todo.yaml`.)*

Verify that `taskpulse-api-svc.yaml` matches this structure (exact fields, ignoring harmless auto-generated `status: {}` or `creationTimestamp: null` lines):

```yaml
apiVersion: v1
kind: Service
metadata:
  name: taskpulse-api-svc
  namespace: ckad-m07
spec:
  type: ClusterIP
  selector:
    app: taskpulse
    tier: api
  ports:
    - protocol: TCP
      port: 80
      targetPort: 8080
```

*(Notice `type: ClusterIP` is the default when omitted, so `kubectl expose` may omit it—Kubernetes automatically sets `type: ClusterIP` when applied!)*

#### Step 3: Apply the Manifest and Watch `EndpointSlices` & Load Balancing Live
Apply the Service to the cluster:

```bash
kubectl apply -f taskpulse-api-svc.yaml
```

Now inspect the newly allocated virtual `ClusterIP`, check its live `EndpointSlice` roster, and send 4 HTTP requests from `dns-client` in the *other* namespace (`ckad-m07-client`):

```bash
kubectl -n ckad-m07 get svc taskpulse-api-svc
kubectl -n ckad-m07 get endpointslices -l kubernetes.io/service-name=taskpulse-api-svc -o wide

for i in 1 2 3 4; do
  kubectl -n ckad-m07-client exec dns-client -- wget -qO- http://taskpulse-api-svc.ckad-m07.svc.cluster.local/
  echo ""
done
```

Expected output:
- `get svc` shows `TYPE: ClusterIP`, a virtual `CLUSTER-IP` like `10.96.x.y`, and `PORT(S): 80/TCP`.
- `get endpointslices` shows `PORTS: 8080` and **two** Pod IPs under `ENDPOINTS` matching your two `taskpulse-api` Pods.
- In the 4 JSON responses, watch the `"hostname"` field bounce between your two Pod names (`taskpulse-api-...-aaaaa` and `taskpulse-api-...-bbbbb`)—that's `kube-proxy` load-balancing across every Ready entry on the desk roster!

---

## Part 2: Opening an Outside Line (`NodePort` and the Other Service Types) *(~20 min)*

> [!NOTE]
> **Vocabulary Box — New Terms Here**
> - **`NodePort`** — A `Service` type that builds on `ClusterIP` by opening one static port (valid range **`30000–32767`**) on *every* cluster node's network interface so external callers can reach your Pods via `<AnyNodeIP>:<nodePort>`.
> - **`LoadBalancer`** — A `Service` type for cloud environments (AWS, GCP, Azure, or on-prem MetalLB) that builds on `NodePort` by automatically provisioning an external load balancer that forwards traffic into `<NodeIP>:<nodePort>`.
> - **`ExternalName`** — A special `Service` with **no** virtual IP, **no** selector, and **no** `EndpointSlice`; instead, CoreDNS returns a DNS `CNAME` alias pointing callers to an external hostname (like `db.corp.internal`).

### How It Works Under the Hood

A `ClusterIP` is a private virtual IP that only exists inside the nodes' `iptables`/`nftables` tables. Your laptop or an external system outside the cluster has no route to `10.96.x.y`. That's why Kubernetes offers three additional Service types—each building cleanly on the layer below it:

| Service Type | Has `ClusterIP`? | Has `EndpointSlice`? | How Traffic Reaches Pods | Typical Use Case |
| :--- | :--- | :--- | :--- | :--- |
| **`ClusterIP`** *(default)* | Yes | Yes | Internal `<ClusterIP>:<port>` → Pod `<targetPort>` | Internal microservice-to-microservice calls |
| **`NodePort`** | Yes *(inherits it!)* | Yes | External `<AnyNodeIP>:<nodePort>` → `kube-proxy` → Pod `<targetPort>` | Direct node access, local labs, foundation for `LoadBalancer` |
| **`LoadBalancer`** | Yes *(inherits both!)* | Yes | External Cloud LB IP → `<NodeIP>:<nodePort>` → Pod `<targetPort>` | Public cloud exposure for TCP/UDP or Ingress Controllers |
| **`ExternalName`** | **No** | **No** | CoreDNS returns a `CNAME` to `spec.externalName` | Giving an external database/API a local cluster DNS alias |

**How `NodePort` routes traffic even when a node has zero matching Pods:**
When you create a `NodePort` Service with `nodePort: 30090`, `kube-proxy` opens port `30090` on **every node in the cluster**—even a node not running a single `taskpulse-api` Pod! If an external client connects to `WorkerNode2:30090` and the Ready Pods live on `WorkerNode1`, `WorkerNode2`'s `kube-proxy` DNATs the packet and forwards it across the Calico cluster network straight to a Ready Pod on `WorkerNode1`.

**The Three-Door Port Mental Model (memorize this for CKAD!):**
```text
External Client ──► Node IP : 30090 (nodePort)
                         │
                         ▼ (also reachable internally via ClusterIP : 80 [port])
                    kube-proxy DNAT
                         │
                         ▼
                    Pod IP  : 8080  (targetPort -> containerPort)
```

---

### Worked Example — Anatomy of a `NodePort` Service

Here is the exact same `billing-api` Service upgraded to `NodePort` on static port `30150`:

```yaml
apiVersion: v1
kind: Service
metadata:
  name: billing-nodeport
  namespace: finance
spec:
  type: NodePort                 # <-- Builds on ClusterIP + opens port 30150 on every node
  selector:
    app: billing
    tier: backend
  ports:
    - name: http
      protocol: TCP
      port: 80                   # <-- Internal ClusterIP port (door on the Service)
      targetPort: 5000           # <-- Container listening port (door on the Pod)
      nodePort: 30150            # <-- Static port on every node (must be 30000-32767; omitted = random)
```

> **Quick CLI Tip:** `kubectl expose` accepts `--type=NodePort`, which scaffolds the entire YAML cleanly, **but** it has no `--node-port` flag! So the fastest exam pattern is: generate the YAML with `--dry-run=client -o yaml`, add the single `nodePort: 30090` line under `spec.ports[0]`, and `kubectl apply -f`.

---

### Mission 2 — Open a Static Door on Every Node (`taskpulse-nodeport`)

**Goal:** Create a `NodePort` Service in namespace `ckad-m07` named `taskpulse-nodeport` selecting `app=taskpulse, tier=api` with `port: 80`, `targetPort: 8080`, and static `nodePort: 30090`.

#### Step 1: Generate the Starter YAML
Let `kubectl expose` build the skeleton for you:

```bash
kubectl -n ckad-m07 expose deployment taskpulse-api \
  --name=taskpulse-nodeport \
  --type=NodePort \
  --port=80 \
  --target-port=8080 \
  --dry-run=client -o yaml > taskpulse-nodeport.yaml
```

#### Step 2: Add `nodePort: 30090`
Open `taskpulse-nodeport.yaml` in your editor (`nano taskpulse-nodeport.yaml` or `vim taskpulse-nodeport.yaml`) and add `nodePort: 30090` inside the `ports:` item so the file looks like this:

```yaml
apiVersion: v1
kind: Service
metadata:
  name: taskpulse-nodeport
  namespace: ckad-m07
spec:
  type: NodePort
  selector:
    app: taskpulse
    tier: api
  ports:
    - name: http
      protocol: TCP
      port: 80
      targetPort: 8080
      nodePort: 30090
```

*(Make sure `nodePort: 30090` is lined up directly beneath `targetPort: 8080`—YAML indentation matters!)*

#### Step 3: Apply and Test Both Doors (Node IP `:30090` AND Internal Service `:80`)
Apply the manifest and inspect it:

```bash
kubectl apply -f taskpulse-nodeport.yaml
kubectl -n ckad-m07 get svc taskpulse-nodeport
```

Expected output:
```text
NAME                 TYPE       CLUSTER-IP     EXTERNAL-IP   PORT(S)        AGE
taskpulse-nodeport   NodePort   10.96.xx.yy    <none>        80:30090/TCP   5s
```

Look at `80:30090/TCP` (Service port `80` mapped to Node port `30090`), and notice it **still** got a `CLUSTER-IP` too! Now test reaching `taskpulse-api` directly through a cluster node's `InternalIP` on port `30090`, and also via its internal DNS name:

```bash
NODE_IP=$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')
echo "Testing Node IP: ${NODE_IP}:30090"
kubectl -n ckad-m07-client exec dns-client -- wget -qO- "http://${NODE_IP}:30090/" && echo ""
kubectl -n ckad-m07-client exec dns-client -- wget -qO- "http://taskpulse-nodeport.ckad-m07.svc.cluster.local/" && echo ""
```

Both commands should return live TaskPulse JSON (`"app": "taskpulse-api"`)!

---

## Part 3: "Skip the Receptionist—Give Me Their Direct Cell Numbers" (Headless Services) *(~20 min)*

> [!NOTE]
> **Vocabulary Box — New Terms Here**
> - **Headless Service (`clusterIP: None`)** — A `Service` with **no** virtual IP and **no** `kube-proxy` load balancing; instead of returning one receptionist IP, CoreDNS returns every Ready Pod's direct IP as separate DNS `A` records.
> - **DNS `A` Record** — A standard DNS "Address" record mapping a hostname directly to an IPv4 address (a `ClusterIP` Service gets 1 `A` record pointing to its virtual IP; a Headless Service gets one `A` record *per Ready Pod*).
> - **Immutable Field** — A Kubernetes field (like `spec.clusterIP`) that cannot be modified in place after creation; changing it requires deleting and recreating the resource.

### How It Works Under the Hood

Load balancing behind one virtual IP is perfect for stateless web APIs, where you don't care *which* replica answers. But what if you're running a clustered database (PostgreSQL primary + replicas), Kafka brokers, Elasticsearch, or a StatefulSet where clients need to **discover every individual Pod IP and connect to specific peers directly**?

Setting **`spec.clusterIP: None`** creates a **Headless Service**:
1. Kubernetes allocates **no virtual IP** (`CLUSTER-IP` shows `None`).
2. `kube-proxy` programs **zero** `iptables`/`nftables` DNAT rules for it.
3. Kubernetes **still** maintains an `EndpointSlice` tracking every Ready Pod matching `spec.selector`.
4. CoreDNS reads that `EndpointSlice` and responds to DNS lookups with **all Ready Pod IPs directly** as multiple `A` records!

```text
Standard ClusterIP DNS lookup:
  taskpulse-api-svc.ckad-m07.svc.cluster.local   -->  A  10.96.x.y    (1 virtual receptionist IP)

Headless Service (clusterIP: None) DNS lookup:
  taskpulse-headless.ckad-m07.svc.cluster.local  -->  A  192.168.1.14 (Pod 1 direct IP)
                                                      A  192.168.2.21 (Pod 2 direct IP)
```

**Why `port: 8080` instead of `port: 80` on a Headless Service?**
Because `kube-proxy` is completely skipped! There is nobody in the middle translating port `80` → `8080`. When a client resolves `taskpulse-headless` and gets `192.168.1.14`, it connects **straight to that Pod's container port (`8080`)**. Matching `port: 8080` and `targetPort: 8080` accurately reflects the port clients must dial.

> **Exam Trap — `spec.clusterIP` is Immutable!**
> ```bash
> ❌ Broken:  kubectl -n ckad-m07 edit svc taskpulse-api-svc   # Changing clusterIP -> None FAILS!
>             # Error: spec.clusterIP: Invalid value: "None": field is immutable
>
> ✅ Fixed:   Delete the old Service (`kubectl delete svc ...`) and recreate it with `clusterIP: None`.
> ```

---

### Worked Example — Anatomy of a Headless Service

Here is our fictional `billing-api` exposed as a Headless Service:

```yaml
apiVersion: v1
kind: Service
metadata:
  name: billing-headless
  namespace: finance
spec:
  clusterIP: None                # <-- THE headless switch! Disables VIP & kube-proxy DNAT
  selector:
    app: billing
    tier: backend
  ports:
    - name: http
      protocol: TCP
      port: 5000                 # <-- Matches containerPort because clients hit Pods directly!
      targetPort: 5000
```

---

### Mission 3 — Create a Headless Service (`taskpulse-headless`)

**Goal:** Create a Headless Service (`clusterIP: None`) in namespace `ckad-m07` named `taskpulse-headless` selecting `app=taskpulse` and `tier=api`, with `port: 8080` and `targetPort: 8080`.

#### Step 1: Write `taskpulse-headless.yaml`
Create `taskpulse-headless.yaml` (or complete Task 3 in `starter/services-todo.yaml`):

```bash
cat <<'EOF' > taskpulse-headless.yaml
apiVersion: v1
kind: Service
metadata:
  name: taskpulse-headless
  namespace: ckad-m07
spec:
  clusterIP: None
  selector:
    app: taskpulse
    tier: api
  ports:
    - name: http
      protocol: TCP
      port: 8080
      targetPort: 8080
EOF
```

#### Step 2: Apply and Verify `CLUSTER-IP` Is `None`

```bash
kubectl apply -f taskpulse-headless.yaml
kubectl -n ckad-m07 get svc taskpulse-headless
kubectl -n ckad-m07 get endpointslices -l kubernetes.io/service-name=taskpulse-headless
```

Expected output: `CLUSTER-IP` literally prints `None`, yet the `EndpointSlice` still lists both Ready Pod IPs!

#### Step 3: Before You Run It — Predict!

You're about to run `nslookup` against both `taskpulse-api-svc` and `taskpulse-headless`, then list the Pod IPs with `kubectl get pods -o wide`.

**Pause and predict:** How many `Address:` lines will `taskpulse-api-svc` return vs. `taskpulse-headless`—and where will those exact IP addresses appear in `kubectl get pods -o wide`?

Test your prediction now:

```bash
kubectl -n ckad-m07-client exec dns-client -- nslookup taskpulse-api-svc.ckad-m07.svc.cluster.local
kubectl -n ckad-m07-client exec dns-client -- nslookup taskpulse-headless.ckad-m07.svc.cluster.local
kubectl -n ckad-m07 get pods -o wide
```

Look at those matching Pod IPs—`taskpulse-api-svc` returned **1** virtual `10.96.x.y` address, while `taskpulse-headless` bypassed the receptionist completely and handed back **both** `192.168.x.y` Pod IPs directly!

Now verify live HTTP directly on `:8080`:

```bash
kubectl -n ckad-m07-client exec dns-client -- wget -qO- http://taskpulse-headless.ckad-m07.svc.cluster.local:8080/ && echo ""
```

---

## Part 4: Rescue Two Broken Services (The #1 & #2 Exam Failure Modes) *(~25 min)*

> [!NOTE]
> **Vocabulary Box — New Terms Here**
> - **Selector Mismatch (`Empty EndpointSlice`)** — A label typo in `spec.selector` causes zero Pods to match the Service, leaving its `EndpointSlice` completely empty (`<none>`).
> - **Port Mismatch (`Connection refused`)** — The selector matches and the `EndpointSlice` *looks* totally healthy with Ready Pod IPs, yet `targetPort` points to a port nothing is listening on inside the container, so the Pod's kernel rejects packets immediately with TCP `RST` (`Connection refused`).

### How It Works Under the Hood (The 3-Step Debugging Playbook)

Kubernetes is brutally polite when you misconfigure a Service: it prints `service/my-svc created` and **never warns you** if zero Pods match your selector or if nothing is listening on `targetPort`.

Whenever a Service doesn't work on the CKAD exam (or in real production), run this exact 3-step Linux/Kubernetes diagnostic checklist—it finds the bug in under 30 seconds every single time:

1. **Check the `EndpointSlice` first (`kubectl get endpointslices -l kubernetes.io/service-name=<svc>`).**
   - **Empty (`<none>`)?** The Service has zero Ready Pods behind it. Compare `kubectl describe svc <svc>` (`Selector:`) character-by-character against `kubectl get pods --show-labels`. Also check if matching Pods are `1/1 Ready` (an unready Pod is omitted from active endpoints).
2. **Endpoints ARE populated, yet `curl`/`wget` fails with `Connection refused`?**
   - That proves DNS worked, the Service selector matched, and the packet reached the Pod's IP—**but no process inside the container is listening on `targetPort`!**
   - Compare `TargetPort:` in `kubectl describe svc <svc>` against `containerPort` on the Pod/Deployment (and confirm the app binds `0.0.0.0`, not `127.0.0.1`).
3. **Endpoints AND ports match, yet requests hang until timeout?**
   - Check for a blocking `NetworkPolicy` (which you'll master in Module 08!).

| Mode | ❌ Broken Symptom | What's Actually Wrong | ✅ How to Spot It Instantly |
| :--- | :--- | :--- | :--- |
| **Selector mismatch** | `EndpointSlice` has **zero addresses** (`<none>` in `describe svc`) | A label typo means no Pods match `spec.selector` | Compare `describe svc` `Selector:` vs. `get pods --show-labels` |
| **`targetPort` mismatch** | `EndpointSlice` **IS populated** (looks healthy!), yet `wget` gets `Connection refused` | `kube-proxy` forwards packets to a port nothing listens on inside the Pod | Compare `describe svc` `TargetPort:` vs. Pod `containerPort` |

`setup.sh` planted two broken Services in `ckad-m07` (`starter/broken-selector-svc.yaml` and `starter/broken-port-svc.yaml`) representing these exact two failure modes.

### Before You Run It — Predict!

Before changing a single line of YAML, inspect the `EndpointSlices` of both broken Services.

**Pause and predict:** Which of `broken-selector-svc` and `broken-port-svc` will show **empty** endpoints, and which one will deceptively show **both Ready Pod IPs** even though HTTP requests fail?

Check now:

```bash
kubectl -n ckad-m07 get endpointslices -l kubernetes.io/service-name=broken-selector-svc
kubectl -n ckad-m07 get endpointslices -l kubernetes.io/service-name=broken-port-svc
```

Watch how `broken-port-svc` *looks* completely healthy (`ENDPOINTS` shows two IPs, `PORTS: 9090`), yet watch what happens when you hit both from `dns-client`:

```bash
kubectl -n ckad-m07-client exec dns-client -- wget -T 2 -qO- http://broken-selector-svc.ckad-m07.svc.cluster.local/ || echo "broken-selector-svc FAILED"
kubectl -n ckad-m07-client exec dns-client -- wget -T 2 -qO- http://broken-port-svc.ckad-m07.svc.cluster.local/ || echo "broken-port-svc FAILED"
```

---

### Mission 4 — Diagnose & Repair Both Broken Services

**Goal:** Fix both `broken-selector-svc` and `broken-port-svc` in namespace `ckad-m07` so both select `taskpulse-api` (`app=taskpulse`, `tier=api`) and route Service port `80` → `targetPort: 8080`.

#### Step 1 (Full Guided Walkthrough) — Fix `broken-selector-svc`

1. **Inspect the bug side-by-side with the live Pod labels:**
   ```bash
   kubectl -n ckad-m07 describe svc broken-selector-svc
   kubectl -n ckad-m07 get pods --show-labels
   ```
   Look at the `Selector:` and `Endpoints:` lines from `describe svc`:
   ```text
   ❌ Broken:
   Selector:          app=taskpulse-wrong
   Endpoints:         <none>

   Live Pods have:
   LABELS:            app=taskpulse,tier=api
   ```
   The typo `app: taskpulse-wrong` matched zero Pods!

2. **Copy the starter file and fix the selector** (copying keeps `starter/` intact if you ever re-run `./setup.sh`—or you can edit live with `kubectl -n ckad-m07 edit svc broken-selector-svc`):
   ```bash
   cp starter/broken-selector-svc.yaml fixed-selector-svc.yaml
   ```
   Open `fixed-selector-svc.yaml` and make this exact `❌ Broken` → `✅ Fixed` change:
   ```yaml
   # ❌ Broken:
     selector:
       app: taskpulse-wrong

   # ✅ Fixed:
     selector:
       app: taskpulse
       tier: api
   ```
   Apply your fixed manifest:
   ```bash
   kubectl apply -f fixed-selector-svc.yaml
   ```

3. **Verify the fix immediately:**
   ```bash
   kubectl -n ckad-m07 get endpointslices -l kubernetes.io/service-name=broken-selector-svc
   kubectl -n ckad-m07-client exec dns-client -- wget -T 3 -qO- http://broken-selector-svc.ckad-m07.svc.cluster.local/ && echo ""
   ```
   You should see **2** Ready Pod IPs and live TaskPulse JSON!

#### Step 2 (Your Turn — Small Guided Tweak!) — Fix `broken-port-svc`

Now apply the exact same 3-step diagnostic method to `broken-port-svc`:

1. **Inspect `broken-port-svc` and compare `TargetPort` against `taskpulse-api`'s `containerPort`:**
   ```bash
   kubectl -n ckad-m07 describe svc broken-port-svc
   kubectl -n ckad-m07 get deploy taskpulse-api -o jsonpath='{.spec.template.spec.containers[0].ports}{"\n"}'
   ```
2. **Copy `starter/broken-port-svc.yaml` to `fixed-port-svc.yaml`**, spot the single wrong number (hint: `targetPort` is pointing to a port nothing listens on!), fix it to match `taskpulse-api`'s `containerPort`, and apply with `kubectl apply -f fixed-port-svc.yaml` (or edit live with `kubectl -n ckad-m07 edit svc broken-port-svc`).

<details>
<summary>Check your fix for broken-port-svc</summary>

In `fixed-port-svc.yaml`, change `targetPort: 9090` → `targetPort: 8080`:

```yaml
apiVersion: v1
kind: Service
metadata:
  name: broken-port-svc
  namespace: ckad-m07
spec:
  type: ClusterIP
  selector:
    app: taskpulse
    tier: api
  ports:
    - name: http
      protocol: TCP
      port: 80
      targetPort: 8080
```

Then run `kubectl apply -f fixed-port-svc.yaml`.

</details>

3. **Verify `broken-port-svc` works live:**
   ```bash
   kubectl -n ckad-m07 get endpointslices -l kubernetes.io/service-name=broken-port-svc
   kubectl -n ckad-m07-client exec dns-client -- wget -T 3 -qO- http://broken-port-svc.ckad-m07.svc.cluster.local/ && echo ""
   ```
   Notice `PORTS` in the `EndpointSlice` flipped from `9090` to `8080`, and `wget` now returns live TaskPulse JSON instead of `Connection refused`!

---

## Part 5: The Cluster Phonebook (`CoreDNS` Across Namespaces) *(~15 min)*

> [!NOTE]
> **Vocabulary Box — New Terms Here**
> - **CoreDNS** — The cluster's built-in DNS server (running as Pods in `kube-system` behind the `kube-dns` Service, typically at `10.96.0.10`) that translates Service names into IP addresses.
> - **FQDN (`<svc>.<ns>.svc.cluster.local`)** — Fully Qualified Domain Name: a Service's complete, unambiguous cluster-wide DNS address that resolves identically from *any* namespace.
> - **`/etc/resolv.conf` Search Domains** — A standard Linux DNS configuration file injected into every container by `kubelet`; it tells the Pod's resolver which domain suffixes to automatically append to short hostnames.
> - **`nslookup`** — A lightweight command-line tool that queries DNS (CoreDNS) and prints the IP address(es) returned for a hostname.

### How It Works Under the Hood

Why did we keep typing `taskpulse-api-svc.ckad-m07.svc.cluster.local` earlier instead of just `taskpulse-api-svc`?

Because Kubernetes uses standard Linux DNS! Whenever `kubelet` starts a container inside a Pod, it automatically generates an `/etc/resolv.conf` file inside that container pointing to CoreDNS (`10.96.0.10`) and listing **the Pod's own namespace first** in the `search` path.

For our `dns-client` Pod sitting in namespace `ckad-m07-client`, `/etc/resolv.conf` looks like this:

```text
search ckad-m07-client.svc.cluster.local svc.cluster.local cluster.local
nameserver 10.96.0.10
options ndots:5
```

Trace what Linux's DNS resolver actually sends to CoreDNS when `dns-client` (in `ckad-m07-client`) looks up three different names:

1. **Short name (`taskpulse-api-svc`)** — *0 dots* (less than `ndots:5`), so Linux appends the search domains in order:
   - Tries `taskpulse-api-svc.ckad-m07-client.svc.cluster.local` → **NXDOMAIN** (wrong namespace!)
   - Tries `taskpulse-api-svc.svc.cluster.local` → **NXDOMAIN**
   - Tries `taskpulse-api-svc.cluster.local` → **NXDOMAIN**
   - Result: **FAILS!** Bare short names only work inside the *same* namespace (like dialing a 4-digit office extension—it only rings desks on your own floor).
2. **Short cross-namespace name (`taskpulse-api-svc.ckad-m07`)** — *1 dot*, so Linux appends the search domains:
   - Tries `taskpulse-api-svc.ckad-m07.ckad-m07-client.svc.cluster.local` → NXDOMAIN
   - Tries `taskpulse-api-svc.ckad-m07.svc.cluster.local` → **FOUND! (`10.96.x.y`)**
3. **Full FQDN (`taskpulse-api-svc.ckad-m07.svc.cluster.local`)** — works unconditionally from *every* namespace in the cluster and is the gold standard on the CKAD exam!

```text
❌ Broken from ckad-m07-client:  http://taskpulse-api-svc
✅ Works (short cross-ns):       http://taskpulse-api-svc.ckad-m07
✅ Best on CKAD (full FQDN):     http://taskpulse-api-svc.ckad-m07.svc.cluster.local
```

---

### Worked Example — Running Commands Inside a Pod and Saving Proof to a Host File

To run multiple commands inside a Pod (`nslookup` + `wget`) and capture their combined stdout into a file on your **Ubuntu host** (`/tmp/...`), wrap them inside `sh -c '...'` and put the shell redirection `> /tmp/...` **outside** the quotes (so the redirection runs on your host, not inside the Pod!):

```bash
kubectl -n client-ns exec my-client -- sh -c \
  'nslookup billing-api-svc.finance.svc.cluster.local && wget -qO- http://billing-api-svc.finance.svc.cluster.local/' \
  > /tmp/example-dns.txt
```

Notice the difference:
- `sh -c 'cmd1 && cmd2' > /tmp/file.txt` → writes `/tmp/file.txt` on your **host machine** (what we want!).
- `sh -c 'cmd1 && cmd2 > /tmp/file.txt'` → writes `/tmp/file.txt` *inside the container*, where `./verify.sh` on your host can't see it!

---

### Mission 5 — Capture Live Cross-Namespace DNS & HTTP Proof

**Goal:** From the `dns-client` Pod in namespace `ckad-m07-client`, resolve `taskpulse-api-svc.ckad-m07.svc.cluster.local` with `nslookup`, fetch `http://taskpulse-api-svc.ckad-m07.svc.cluster.local/` with `wget`, and save **both** outputs into `/tmp/m07-dns.txt` on your host machine.

#### Step 1: Peek at `/etc/resolv.conf` and Watch Short-Name Lookup Fail vs. FQDN Succeed
See the Linux search-domain mechanics with your own eyes first:

```bash
kubectl -n ckad-m07-client exec dns-client -- cat /etc/resolv.conf
kubectl -n ckad-m07-client exec dns-client -- nslookup taskpulse-api-svc || echo "Bare name failed across namespaces (expected!)"
kubectl -n ckad-m07-client exec dns-client -- nslookup taskpulse-api-svc.ckad-m07.svc.cluster.local
```

#### Step 2: Capture Both `nslookup` and HTTP JSON Output Into `/tmp/m07-dns.txt`
Run both commands via `kubectl exec` and redirect stdout to `/tmp/m07-dns.txt` on your host:

```bash
{
  kubectl -n ckad-m07-client exec dns-client -- nslookup taskpulse-api-svc.ckad-m07.svc.cluster.local
  kubectl -n ckad-m07-client exec dns-client -- wget -qO- http://taskpulse-api-svc.ckad-m07.svc.cluster.local/
  echo ""
} > /tmp/m07-dns.txt
```

#### Step 3: Inspect `/tmp/m07-dns.txt`
Verify your proof file is non-empty and contains both the FQDN (`taskpulse-api-svc.ckad-m07.svc.cluster.local`) and the JSON response (`"app": "taskpulse-api"`):

```bash
cat /tmp/m07-dns.txt
```

Expected output:
```text
Server:		10.96.0.10
Address:	10.96.0.10:53

Name:	taskpulse-api-svc.ckad-m07.svc.cluster.local
Address: 10.96.xx.yy

{"app": "taskpulse-api", "version": "2.0", "environment": "m07-services", "hostname": "taskpulse-api-...", ...}
```

---

## Verify & Lock It In *(~10 min)*

Run the automated verifier to test every Service, `EndpointSlice`, live cross-namespace HTTP call, and `/tmp/m07-dns.txt`:

```bash
./verify.sh
```

Wait until every line prints `[PASS]`—then you can also compare your manifests against `solution/solution.md`.

### Teach It Back (Active Recall)

Try answering these out loud in your own words before peeking:

1. **One of your two `taskpulse-api` Pods starts failing its `readinessProbe`, while the Service stays untouched. What happens to incoming requests, and which Kubernetes object reflects the change?**
   <details>
   <summary>Check your explanation</summary>
   The EndpointSlice controller flips that Pod's endpoint to <code>ready: false</code>. Every node's <code>kube-proxy</code> immediately drops it from the Linux DNAT pool, so 100% of new traffic goes cleanly to the single Ready Pod until the unhealthy one recovers.
   </details>

2. **A teammate says, *"My `payments-svc` has 3 Ready IPs in `kubectl get endpointslices`, so the Service config must be fine—it's got to be a firewall!"* Yet callers get `Connection refused`. What do you check first?**
   <details>
   <summary>Check your explanation</summary>
   Check <code>targetPort</code> vs. the container's actual listening port (and confirm the app listens on <code>0.0.0.0</code>, not <code>127.0.0.1</code>). Having Ready IPs in EndpointSlices only proves the <em>selector</em> matches—it does not verify that anything is listening on <code>targetPort</code>!
   </details>

3. **You tried to convert an existing `ClusterIP` Service into a Headless Service with `kubectl edit svc`, and the API server rejected it. Why, and what's the fix?**
   <details>
   <summary>Check your explanation</summary>
   <code>spec.clusterIP</code> is immutable after creation. You must delete the Service and recreate it with <code>clusterIP: None</code>.
   </details>

4. **Why does a Pod in namespace `payments` fail to reach `http://orders-svc` in namespace `orders`, and what exact DNS name should it use instead?**
   <details>
   <summary>Check your explanation</summary>
   The Pod's <code>/etc/resolv.conf</code> searches <code>payments.svc.cluster.local</code> first, so bare names only resolve inside the caller's own namespace. Use <code>orders-svc.orders.svc.cluster.local</code> (or at least <code>orders-svc.orders</code>).
   </details>

---

**Up Next → Module 08:** Services work—too well! Right now *any* Pod in the cluster (even a rogue one) can hit your API, and external users still have to juggle ugly NodePorts. Next, you'll put a smart L7 hotel concierge (**Traefik Ingress**) at the front door and install real **Calico NetworkPolicy** keycard locks on every room.
