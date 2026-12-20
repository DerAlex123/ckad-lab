# Module 07 — Services, EndpointSlices & CoreDNS

> *CKAD Focus: Services & Networking (20% of the exam) — Services, EndpointSlices, CoreDNS, and live troubleshooting.*
> *Need a refresher on an earlier term? Check the [Plain-English Glossary](../../docs/glossary.md).*

---

## The Problem Today

In Module 06, you locked down TaskPulse with RBAC, security contexts, and resource guardrails. The app is safe and healthy—except nobody else in the cluster can reliably find it.

Right now, two `taskpulse-api` Pods are running in namespace `ckad-m07`, each with a temporary IP like `192.168.1.14`. The moment a Deployment rolls out or a Pod crashes, that IP vanishes and a new one takes its place. Meanwhile, another team's client Pod (`dns-client`) sits in a completely different namespace (`ckad-m07-client`) waiting to call your API—and two existing Services in `ckad-m07` are mysteriously broken.

Today you'll give TaskPulse stable phone numbers, wire up the cluster phonebook, and rescue those two broken Services.

### First: Set the Stage

Run the setup script to spin up `ckad-m07` (`taskpulse-api` with 2 replicas + two broken Services) and `ckad-m07-client` (`dns-client`):

```bash
cd ~/ckad-lab/modules/07-services-and-dns
./setup.sh
```

Take a quick look at what just landed in your cluster:

```bash
kubectl -n ckad-m07 get deploy,pods,svc,endpointslices --show-labels
kubectl -n ckad-m07-client get pods
```

*(Need a blank canvas? Partial skeletons with `# TODO` prompts live in `starter/`, or you can generate manifests on the fly with `--dry-run=client -o yaml`.)*

---

## Part 1: The Receptionist With a Live Desk Roster (`ClusterIP` + `EndpointSlices`)

> [!NOTE]
> **Vocabulary Box — New Terms Here**
> - **Ephemeral Pod IP** — A temporary IP address assigned to a Pod that vanishes the moment the Pod crashes, restarts, or gets replaced during a rollout.
> - **`Service`** — A stable virtual IP and DNS name that automatically forwards traffic to whichever healthy Pods match its label selector.
> - **`ClusterIP`** — The default `Service` type: a virtual IP reachable only *inside* the cluster (never exposed to the outside internet).
> - **`port` vs. `targetPort` vs. `containerPort`** — `port` is the door callers dial on the Service (`80`); `targetPort` is the port the Service forwards traffic to (`8080`); `containerPort` is the port your app actually listens on inside the container (`8080`).
> - **`kube-proxy`** — A background agent on every node that turns Services into Linux kernel packet-rewriting rules (**DNAT** — Destination Network Address Translation) so packets land directly on a healthy Pod.
> - **`EndpointSlice`** — The live backing roster of healthy Pod IPs currently wired to a Service (automatically updated whenever a Pod's `readinessProbe` changes).

Think of a Kubernetes **Service** as a **permanent office phone number with a receptionist**. Callers never memorize employees' shifting personal cell numbers (Pod IPs)—they dial one stable number (the Service's virtual `ClusterIP` or its DNS name), and the receptionist routes the call to whoever is on duty.

How does the receptionist know which Pods are actually available? Through a live desk roster called an **`EndpointSlice`**. Kubernetes constantly watches Pod labels matching the Service's `spec.selector`, and it automatically crosses off any Pod whose `readinessProbe` fails (or that is shutting down). Zero traffic ever hits a Pod that isn't ready.

```mermaid
flowchart LR
    Client["dns-client Pod<br/>(ckad-m07-client)"] -->|"1. Who is taskpulse-api-svc?"| CoreDNS["CoreDNS Phonebook"]
    CoreDNS -->|"2. Dial 10.96.x.y"| Client
    Client -->|"3. TCP :80 -> 10.96.x.y"| KubeProxy["Node Kernel<br/>(kube-proxy DNAT)"]
    KubeProxy -->|"4a. Pod A :8080 (Ready)"| PodA["taskpulse-api Pod A<br/>app=taskpulse, tier=api"]
    KubeProxy -->|"4b. Pod B :8080 (Ready)"| PodB["taskpulse-api Pod B<br/>app=taskpulse, tier=api"]
    PodC["Unready Pod<br/>readinessProbe failing"] -.->|"Crossed off EndpointSlice"| KubeProxy
```

> **Wait—why isn't there a "Service Pod" running anywhere?**
> A `ClusterIP` is a *virtual* IP, not a running proxy container! On every node, `kube-proxy` translates `EndpointSlices` straight into Linux kernel packet-rewriting rules (DNAT). When a packet heads for `<ClusterIP>:80`, the kernel rewrites its destination on the fly to `<ReadyPodIP>:8080`.
> *(And why `EndpointSlices` instead of old `Endpoints`? One giant `Endpoints` object chokes etcd on huge Services, so modern Kubernetes shards Pod IPs into slices of up to 100 entries.)*

### Mission 1 — Give TaskPulse a Stable Internal Number (`taskpulse-api-svc`)

Create a `ClusterIP` Service so any Pod in the cluster can reach `taskpulse-api` on clean HTTP port `80`:

- **Namespace:** `ckad-m07`
- **Service name:** `taskpulse-api-svc`
- **Type:** `ClusterIP`
- **Selector:** `app=taskpulse` and `tier=api`
- **Ports:** Service `port: 80` → container `targetPort: 8080` (TCP)

<details>
<summary>Stuck? Open a nudge</summary>

Check the port schema anytime with `kubectl explain service.spec.ports`.

Or let `kubectl expose` scaffold the YAML for you, inspect the selector it generated, and then apply it:

```bash
kubectl -n ckad-m07 expose deployment taskpulse-api \
  --name=taskpulse-api-svc \
  --port=80 --target-port=8080 \
  --dry-run=client -o yaml
```

Make sure `spec.selector` matches both `app: taskpulse` and `tier: api` before applying! You can also fill in the Task 1 section of `starter/services-todo.yaml`.

</details>

### Watch What's Happening Under the Hood

Inspect the Service, check its live `EndpointSlice` roster, and hit it four times from `dns-client` in the *other* namespace:

```bash
kubectl -n ckad-m07 get svc taskpulse-api-svc
kubectl -n ckad-m07 get endpointslices -l kubernetes.io/service-name=taskpulse-api-svc -o wide

for i in 1 2 3 4; do
  kubectl -n ckad-m07-client exec dns-client -- wget -qO- http://taskpulse-api-svc.ckad-m07.svc.cluster.local/
  echo ""
done
```

Watch the `"hostname"` field in the JSON bounce back and forth between your two `taskpulse-api` replicas—that's `kube-proxy` load-balancing across every Ready entry on the desk roster!

---

## Part 2: Opening an Outside Line (`NodePort` and the Other Service Types)

> [!NOTE]
> **Vocabulary Box — New Terms Here**
> - **`NodePort`** — A `Service` type that builds on `ClusterIP` by opening one static port (valid range **`30000–32767`**) on *every* cluster node so external callers can reach your Pods via `<NodeIP>:<nodePort>`.
> - **`LoadBalancer`** — A `Service` type for cloud environments (AWS, GCP, MetalLB) that automatically provisions an external load balancer in front of a `NodePort`.
> - **`ExternalName`** — A special `Service` with no virtual IP or selector; instead, cluster DNS returns a `CNAME` alias pointing callers to an external hostname (like `db.corp.internal`).

`ClusterIP` only works *inside* the cluster—great for microservice-to-microservice calls, useless if something outside the cluster needs to knock on the door. That's where the other three Service types step in:

- **`NodePort`** builds on top of `ClusterIP` by opening one static port (`30000–32767`) on **every node in the cluster**—even nodes that aren't currently running a `taskpulse-api` Pod. Hit `<AnyNodeIP>:<nodePort>` and `kube-proxy` ferries the packet across the cluster network to a Ready Pod.
- **`LoadBalancer`** goes one layer further in cloud environments (AWS, GCP, MetalLB), provisioning an external load balancer that forwards into that `NodePort`.
- **`ExternalName`** is the oddball: no virtual IP, no selector, no `EndpointSlice`. It simply makes CoreDNS return a `CNAME` pointing to an external hostname like `db.corp.internal`.

### Mission 2 — Open a Static Door on Every Node (`taskpulse-nodeport`)

Expose `taskpulse-api` on a fixed `NodePort` so external callers (or any node IP) can reach it directly:

- **Namespace:** `ckad-m07`
- **Service name:** `taskpulse-nodeport`
- **Type:** `NodePort`
- **Selector:** `app=taskpulse` and `tier=api`
- **Ports:** `port: 80`, `targetPort: 8080`, `nodePort: 30090` (TCP)

<details>
<summary>Stuck? Open a nudge</summary>

`kubectl create service nodeport` makes setting custom selectors clunky, so it's faster to either edit the Task 2 block in `starter/services-todo.yaml` or take your Task 1 manifest, change `type: NodePort`, and add `nodePort: 30090` under `spec.ports[0]`.

Remember the exam port mental model:
- `nodePort` (`30090`) = door on every **Node**
- `port` (`80`) = door on the **Service**
- `targetPort` (`8080`) = door on the **Container**

</details>

### Watch What's Happening Under the Hood

Grab any node's `InternalIP` and hit port `30090` directly—no `ClusterIP` required:

```bash
kubectl -n ckad-m07 get svc taskpulse-nodeport
NODE_IP=$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')
kubectl -n ckad-m07-client exec dns-client -- wget -qO- "http://${NODE_IP}:30090/"
```

Notice `taskpulse-nodeport` *still* has a `ClusterIP` too! Every `NodePort` Service is a `ClusterIP` Service wearing an extra coat.

---

## Part 3: "Skip the Receptionist—Give Me Their Direct Cell Numbers" (Headless Services)

> [!NOTE]
> **Vocabulary Box — New Terms Here**
> - **Headless Service (`clusterIP: None`)** — A `Service` with no virtual IP and no `kube-proxy` load balancing; instead of returning one receptionist IP, cluster DNS returns every Ready Pod's direct IP.
> - **DNS A-record** — A standard DNS "Address" record that maps a hostname directly to an IPv4 address (a Headless Service gets one A-record per Ready Pod).

Sometimes you *don't* want a receptionist picking a random Pod for you. Databases, Kafka brokers, and StatefulSets often need to discover and talk to **every individual Pod IP directly**.

Setting **`spec.clusterIP: None`** creates a **Headless Service**. Kubernetes allocates no virtual IP and `kube-proxy` creates zero load-balancing rules. Instead, when you ask CoreDNS for the Service name, the phonebook hands back **every single Ready Pod IP** as separate DNS `A` records.

```text
Standard ClusterIP DNS lookup:
  taskpulse-api-svc.ckad-m07.svc.cluster.local   -->  A  10.96.x.y    (1 virtual receptionist IP)

Headless Service (clusterIP: None) DNS lookup:
  taskpulse-headless.ckad-m07.svc.cluster.local  -->  A  192.168.1.14 (Pod 1 direct IP)
                                                      A  192.168.2.21 (Pod 2 direct IP)
```

> **Exam Trap — `clusterIP` is written in stone!**
> You cannot edit an existing `ClusterIP` Service into `clusterIP: None` (or vice versa) with `kubectl edit`. Kubernetes will reject the change as immutable—delete and recreate the Service instead.

### Mission 3 — Create a Headless Service (`taskpulse-headless`)

- **Namespace:** `ckad-m07`
- **Service name:** `taskpulse-headless`
- **Headless setting:** `spec.clusterIP: None`
- **Selector:** `app=taskpulse` and `tier=api`
- **Ports:** `port: 8080`, `targetPort: 8080` (TCP)

<details>
<summary>Stuck? Open a nudge</summary>

Check `kubectl explain service.spec.clusterIP` or complete the Task 3 section in `starter/services-todo.yaml`.
Notice why `port` is `8080` here: without `kube-proxy` doing port translation from `80` to `8080`, clients connect straight to the Pod IP on the container's own port (`8080`)!

</details>

### Before You Run It — Predict!

You're about to run `nslookup` (a command-line tool that queries DNS) against both `taskpulse-api-svc` and `taskpulse-headless`, then list the Pod IPs with `kubectl get pods -o wide`.

**Pause and predict:** How many `Address:` lines will `taskpulse-api-svc` return vs. `taskpulse-headless`—and where will those exact IP addresses appear in `kubectl get pods -o wide`?

Now test your prediction:

```bash
kubectl -n ckad-m07-client exec dns-client -- nslookup taskpulse-api-svc.ckad-m07.svc.cluster.local
kubectl -n ckad-m07-client exec dns-client -- nslookup taskpulse-headless.ckad-m07.svc.cluster.local
kubectl -n ckad-m07 get pods -o wide
```

Look at those matching Pod IPs—CoreDNS bypassed the receptionist completely and handed you both direct cell numbers! Also verify HTTP works directly on `:8080`:

```bash
kubectl -n ckad-m07-client exec dns-client -- wget -qO- http://taskpulse-headless.ckad-m07.svc.cluster.local:8080/
```

---

## Part 4: Rescue Two Broken Services (The #1 & #2 Exam Failure Modes)

> [!NOTE]
> **Vocabulary Box — New Terms Here**
> - **Selector Mismatch (`Empty EndpointSlice`)** — A label typo in `spec.selector` causes zero Pods to match the Service, leaving its `EndpointSlice` completely empty (`<none>`).
> - **Port Mismatch (`Connection refused`)** — The selector matches and the `EndpointSlice` *looks* healthy with Ready Pod IPs, yet `targetPort` points to a port nothing is listening on inside the container, so requests fail immediately with `Connection refused`.

Kubernetes is brutally polite when you misconfigure a Service: it prints `service/my-svc created` and **never warns you** if zero Pods match or if the container isn't listening on `targetPort`.

`setup.sh` planted two broken Services in `ckad-m07`: **`broken-selector-svc`** and **`broken-port-svc`**. They represent the exact two failure modes you'll see on the CKAD exam:

| Mode | ❌ Broken Symptom | What's Actually Wrong | ✅ How to Spot It Instantly |
| :--- | :--- | :--- | :--- |
| **Selector mismatch** | `EndpointSlice` has **zero addresses** (`<none>` in `describe svc`) | A label typo means no Pods match `spec.selector` | Compare `kubectl describe svc` selector vs. `kubectl get pods --show-labels` |
| **`targetPort` mismatch** | `EndpointSlice` **IS populated** (looks healthy!), yet curl/wget gets `Connection refused` | `kube-proxy` forwards packets to a port nothing listens on inside the Pod | Compare `targetPort` in `describe svc` vs. `containerPort` on the Pod |

### Before You Run It — Predict!

Before changing a single line of YAML, inspect the `EndpointSlices` of both broken Services.

**Pause and predict:** Which of `broken-selector-svc` and `broken-port-svc` will show **empty** endpoints, and which one will deceptively show **both Ready Pod IPs** even though HTTP requests fail?

Check now:

```bash
kubectl -n ckad-m07 get endpointslices -l kubernetes.io/service-name=broken-selector-svc
kubectl -n ckad-m07 get endpointslices -l kubernetes.io/service-name=broken-port-svc
```

### Mission 4 — Diagnose & Repair Both Broken Services

Fix both Services in namespace `ckad-m07` (in place via `kubectl edit`, `kubectl patch`, or by fixing and applying corrected manifests):

- **`broken-selector-svc`**: must select `taskpulse-api` (`app=taskpulse`, `tier=api`) and route Service port `80` → `targetPort: 8080` so HTTP requests from `dns-client` succeed.
- **`broken-port-svc`**: must select `taskpulse-api` (`app=taskpulse`, `tier=api`) and route Service port `80` → `targetPort: 8080` so HTTP requests from `dns-client` succeed.

<details>
<summary>Stuck? Open a nudge</summary>

Run these three diagnostic commands to see both bugs side-by-side:

```bash
kubectl -n ckad-m07 describe svc broken-selector-svc broken-port-svc
kubectl -n ckad-m07 get pods --show-labels
kubectl -n ckad-m07 get deploy taskpulse-api -o jsonpath='{.spec.template.spec.containers[0].ports}'
```

Look closely at `broken-selector-svc` (`app: taskpulse-wrong`) and `broken-port-svc` (`targetPort: 9090`).
Watch out if using `kubectl patch --type=merge`: make sure `app: taskpulse-wrong` is replaced cleanly with `app: taskpulse` and `tier: api` (or just use `kubectl -n ckad-m07 edit svc <name>`).

</details>

### Watch What's Happening Under the Hood

Confirm both rosters now list 2 Ready Pod IPs and return live TaskPulse JSON:

```bash
kubectl -n ckad-m07 get endpointslices -l kubernetes.io/service-name=broken-selector-svc
kubectl -n ckad-m07 get endpointslices -l kubernetes.io/service-name=broken-port-svc
kubectl -n ckad-m07-client exec dns-client -- wget -T 3 -qO- http://broken-selector-svc.ckad-m07.svc.cluster.local/
kubectl -n ckad-m07-client exec dns-client -- wget -T 3 -qO- http://broken-port-svc.ckad-m07.svc.cluster.local/
```

---

## Part 5: The Cluster Phonebook (`CoreDNS` Across Namespaces)

> [!NOTE]
> **Vocabulary Box — New Terms Here**
> - **CoreDNS** — The cluster's built-in DNS server (usually at `10.96.0.10` in `kube-system`) that translates Service names into IP addresses.
> - **FQDN (`<svc>.<ns>.svc.cluster.local`)** — Fully Qualified Domain Name: a Service's complete, unambiguous cluster-wide DNS address that works from *any* namespace.
> - **Short Name vs. Cross-Namespace DNS** — Every Pod's `/etc/resolv.conf` searches its *own* namespace first, so a bare short name (`taskpulse-api-svc`) only works in the same namespace; calling across namespaces requires `<svc>.<namespace>` or the full FQDN.
> - **`nslookup`** — A lightweight command-line tool for querying DNS (CoreDNS) and printing the IP addresses returned for a hostname.

Why did we keep writing `taskpulse-api-svc.ckad-m07.svc.cluster.local` instead of just `taskpulse-api-svc`?

Every Pod gets an `/etc/resolv.conf` pointing to CoreDNS (`10.96.0.10`) with a search list that starts in **its own namespace**:

```text
nameserver 10.96.0.10
search ckad-m07-client.svc.cluster.local svc.cluster.local cluster.local
```

So dialing a bare name like `taskpulse-api-svc` is like dialing a 4-digit office extension—it only rings desks on *your* floor (`ckad-m07-client`)! To call another floor (`ckad-m07`), you have to include the namespace:

```text
❌ Broken from ckad-m07-client:  http://taskpulse-api-svc
✅ Works (short cross-ns):       http://taskpulse-api-svc.ckad-m07
✅ Best on CKAD (full FQDN):     http://taskpulse-api-svc.ckad-m07.svc.cluster.local
```

### Mission 5 — Capture Live Cross-Namespace DNS & HTTP Proof

From the `dns-client` Pod in namespace `ckad-m07-client`:

1. Resolve the full FQDN `taskpulse-api-svc.ckad-m07.svc.cluster.local` with `nslookup`.
2. Send an HTTP `GET` request to `http://taskpulse-api-svc.ckad-m07.svc.cluster.local/`.
3. Save **both** outputs (the resolved FQDN output AND the HTTP JSON response) into `/tmp/m07-dns.txt` on your host machine.

<details>
<summary>Stuck? Open a nudge</summary>

Run both commands inside one `kubectl exec` and redirect stdout to `/tmp/m07-dns.txt`:

```bash
kubectl -n ckad-m07-client exec dns-client -- sh -c 'nslookup taskpulse-api-svc.ckad-m07.svc.cluster.local && wget -qO- http://taskpulse-api-svc.ckad-m07.svc.cluster.local/' > /tmp/m07-dns.txt
```

Double-check with `cat /tmp/m07-dns.txt` that it contains both `taskpulse-api-svc.ckad-m07.svc.cluster.local` and the JSON containing `taskpulse-api`.

</details>

### Watch What's Happening Under the Hood

Inspect `/tmp/m07-dns.txt`—and just for fun, peek at `dns-client`'s `/etc/resolv.conf` to see the search domains in action:

```bash
cat /tmp/m07-dns.txt
kubectl -n ckad-m07-client exec dns-client -- cat /etc/resolv.conf
```

---

## Verify & Lock It In

Run the automated verifier to test every Service, `EndpointSlice`, live cross-namespace HTTP call, and `/tmp/m07-dns.txt`:

```bash
./verify.sh
```

Wait until every line prints `[PASS]`—only *after* passing should you compare your manifests against `solution/solution.md`.

### Teach It Back (Active Recall)

Try answering these out loud in your own words before peeking:

1. **One of your two `taskpulse-api` Pods starts failing its `readinessProbe`, while the Service stays untouched. What happens to incoming requests, and which Kubernetes object reflects the change?**
   <details>
   <summary>Check your explanation</summary>
   The EndpointSlice controller flips that Pod's endpoint to <code>ready: false</code>. Every node's <code>kube-proxy</code> immediately drops it from the DNAT pool, so 100% of new traffic goes cleanly to the single Ready Pod until the unhealthy one recovers.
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
