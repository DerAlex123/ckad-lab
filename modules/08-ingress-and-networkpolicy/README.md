# Module 08 — Ingress Routing & Zero-Trust NetworkPolicies (Calico)

> ⏱ **Estimated Duration:** ~2h 15m *(reading + hands-on lab + verification)*
>
> *CKAD Focus: Services & Networking (20% of the exam) — `networking.k8s.io/v1` Ingress routing & live CNI-enforced NetworkPolicies.*
> *Need a refresher on an earlier term? Check the [Plain-English Glossary](../../docs/glossary.md).*

---

## The Problem Today *(~10 min)*

In Module 07, you gave TaskPulse stable internal Services and proved CoreDNS works across namespaces. There are just two big problems standing between you and production:

1. **The front door is messy.** TaskPulse now has both a `frontend` (`nginx`) and an `api` (`taskpulse-api`), and you don't want users typing ugly port numbers like `:30090` to reach different microservices. You want one clean domain—`taskpulse.local`—that routes `/api` to the backend and `/` to the frontend.
2. **Every door inside the building is wide open.** Right now, a compromised Pod named `rogue` is sitting right inside namespace `ckad-m08`—and because Kubernetes networking is default-open, `rogue` can freely call `api-svc` and read your API!

Today you'll learn **OSI Layer 4 vs. Layer 7 routing** and how Traefik routes HTTP traffic from your Ubuntu host into your cluster, then master **real Calico CNI `NetworkPolicy` enforcement**—locking down every room in `ckad-m08`, reconnecting DNS, handing out minimal zero-trust keycards, and proving `rogue` gets slammed shut in real time.

### First: Set the Stage & Witness the Wide-Open Network

Seed namespace `ckad-m08` with `frontend`, `api`, `tester` (`role=frontend`), and `rogue` (`role=rogue`):

```bash
cd ~/ckad-lab/modules/08-ingress-and-networkpolicy
./setup.sh
```

Inspect every resource `setup.sh` created—pay close attention to the `LABELS` column:

```bash
kubectl -n ckad-m08 get deploy,pods,svc --show-labels
```

Now see the security hole with your own eyes before we fix anything:

```bash
kubectl -n ckad-m08 exec tester -- wget -T 3 -qO- http://api-svc.ckad-m08.svc.cluster.local/ && echo ""
kubectl -n ckad-m08 exec rogue  -- wget -T 3 -qO- http://api-svc.ckad-m08.svc.cluster.local/ && echo ""
```

Both `tester` **and** `rogue` walked straight into `api-svc` and received live TaskPulse JSON! Let's put a smart HTTP concierge at the entrance first, then bolt every internal door.

---

## Part 1: The Smart Hotel Concierge (Layer 7 `Ingress`) *(~30 min)*

> [!NOTE]
> **Vocabulary Box — New Terms Here**
> - **OSI Layer 4 (L4 — Transport: TCP/UDP) vs. Layer 7 (L7 — Application: HTTP/HTTPS)** — Network layers: **L4** (`Service`) only sees IP addresses and TCP/UDP port numbers, while **L7** (`Ingress`) understands HTTP hostnames (`Host` header), URL paths (`/api` vs. `/`), headers, and TLS certificates.
> - **`Ingress`** — A Kubernetes YAML object (`networking.k8s.io/v1`) that declares L7 HTTP/HTTPS routing rules (like an NGINX or Apache virtual-host config file).
> - **Ingress Controller (Traefik)** — The actual reverse-proxy Pod running inside the cluster that watches `Ingress` objects and forwards live HTTP traffic; without an Ingress Controller (**Traefik** in our cluster), an `Ingress` object does nothing!
> - **`ingressClassName`** — A field on your `Ingress` (here `traefik`) telling Kubernetes *which* Ingress Controller should pick up and enforce those rules.
> - **HTTP `Host` Header** — Metadata sent in every HTTP request (such as `Host: taskpulse.local`) naming the domain requested, allowing a single IP/port to serve dozens of different apps.
> - **`pathType` (`Prefix` vs. `Exact`)** — Controls URL path matching: `Prefix` matches whole `/`-delimited path segments (`/api` matches `/api` and `/api/tasks`, but *not* `/apiv2`), while `Exact` matches character-for-character only.
> - **TLS Termination** — Decrypting incoming HTTPS traffic at the Ingress Controller using a certificate/key stored in a `kubernetes.io/tls` Secret, then forwarding plain HTTP to backend Pods.
> - **Gateway API (`GatewayClass` / `Gateway` / `HTTPRoute`)** — The modern successor to `Ingress` (`gateway.networking.k8s.io/v1`) that separates cluster infrastructure (`Gateway`) from app-level routing (`HTTPRoute`), with native header matching and canary traffic splitting.

### How It Works Under the Hood

1. **Why a `Service` alone cannot do URL routing (Layer 4 vs. Layer 7).**
   In Module 07, you saw that a Kubernetes `Service` is implemented by `kube-proxy` as Linux kernel `iptables`/`nftables` DNAT rules. Those kernel rules operate at **OSI Layer 4 (TCP/UDP)**: they only inspect IP addresses and port numbers—they never open the HTTP payload inside the TCP stream! So a `Service` has no idea whether a browser asked for `http://taskpulse.local/api` or `http://taskpulse.local/`.

2. **How `Ingress` + Traefik work together (and the exact packet journey in this lab!).**
   An **`Ingress`** (`networking.k8s.io/v1`) is purely a **configuration file** declaring Layer 7 HTTP/HTTPS rules. By itself, an `Ingress` does nothing until an **Ingress Controller**—a real reverse-proxy Pod running in your cluster (such as **Traefik**, NGINX Ingress, or HAProxy)—reads it and programs its routing table.

   Trace a single `curl` command from your Ubuntu terminal all the way to a `taskpulse-api` Pod:
   1. On your Ubuntu host, you run `curl -H "Host: taskpulse.local" http://127.0.0.1:8080/api`.
   2. Our `kind` cluster's Docker port mapping forwards host port **`127.0.0.1:8080`** → cluster node **`NodePort 30080`**.
   3. `NodePort 30080` delivers the TCP connection to the **Traefik Ingress Controller Pod** running in namespace `traefik`.
   4. Traefik reads the HTTP request (`Host: taskpulse.local`, path `/api`), matches your `Ingress` rule (with `ingressClassName: traefik`), and picks the **longest matching `Prefix`** (`/api` beats `/`).
   5. Traefik looks up the Ready Pod IPs behind `api-svc` (`EndpointSlice`) and opens a fresh HTTP request directly to an `api` Pod on container port **`8080`**!

```mermaid
flowchart LR
    Host["Ubuntu Host curl<br/>Host: taskpulse.local<br/>http://127.0.0.1:8080"] -->|"kind port map<br/>8080 -> NodePort 30080"| Traefik["Traefik Ingress Controller<br/>(namespace: traefik)"]
    Traefik -->|"Path /api (Prefix)<br/>backend: api-svc:80"| Api["api Pods (role=api)<br/>containerPort 8080"]
    Traefik -->|"Path / (Prefix)<br/>backend: frontend-svc:80"| Fe["frontend Pod (role=frontend)<br/>containerPort 80"]
```

3. **Three CKAD Details to Keep in Your Back Pocket:**
   - **`pathType` rules:**
     - `Prefix` splits on `/` boundaries: `/api` matches `/api`, `/api/`, and `/api/tasks`, but does **not** match `/apiv2`! When multiple `Prefix` paths match (like `/` and `/api`), **longest matching path wins**.
     - `Exact` matches only the exact string (`/api` matches `/api`, not `/api/` or `/api/tasks`).
   - **TLS Termination:** To serve HTTPS, you create a `kubernetes.io/tls` Secret containing `tls.crt` and `tls.key`, and reference it under `spec.tls`:
     ```yaml
     spec:
       tls:
         - hosts:
             - taskpulse.local
           secretName: taskpulse-tls-secret
     ```
   - **Gateway API (`gateway.networking.k8s.io/v1`):** You don't need to configure Gateway API in this lab, but CKAD expects you to know what it is: the newer, role-oriented evolution of Ingress where platform teams manage `GatewayClass` + `Gateway` (listeners/ports/TLS) and application developers attach `HTTPRoute` resources (paths, headers, canary weights).

---

### Worked Example — Anatomy of a Multi-Path `Ingress`

Before wiring up TaskPulse, study this complete worked example for a fictional **`shop.local`** app routing `/orders` → `orders-svc:80` and `/` → `storefront-svc:80`:

```yaml
apiVersion: networking.k8s.io/v1  # <-- Ingress graduated to networking.k8s.io/v1
kind: Ingress
metadata:
  name: shop-ingress
  namespace: retail               # <-- Must be in the SAME namespace as the backend Services!
spec:
  ingressClassName: traefik       # <-- Tells Traefik "these rules belong to you" (don't omit!)
  rules:
    - host: shop.local            # <-- Matches incoming HTTP `Host: shop.local` header
      http:
        paths:
          - path: /orders         # <-- More specific prefix (wins over `/` for /orders/123)
            pathType: Prefix      # <-- Segment-based prefix match
            backend:
              service:
                name: orders-svc  # <-- Target Service in namespace 'retail'
                port:
                  number: 80      # <-- Service's `port` (NOT containerPort!)
          - path: /               # <-- Catch-all prefix for everything else on shop.local
            pathType: Prefix
            backend:
              service:
                name: storefront-svc
                port:
                  number: 80
```

**Fast CKAD CLI Generator — Watch Out for the `*` Trick!**
`kubectl create ingress` can scaffold that entire 25-line YAML in one command—**watch the `*` after each path**:

```bash
# ❌ Trap: omitting `*` makes kubectl default to `pathType: Exact`!
# ✅ Fix:  append `*` to each path so kubectl generates `pathType: Prefix`!
kubectl -n retail create ingress shop-ingress \
  --class=traefik \
  --rule="shop.local/orders*=orders-svc:80" \
  --rule="shop.local/*=storefront-svc:80" \
  --dry-run=client -o yaml > shop-ingress.yaml
```

Always inspect the generated YAML before applying to confirm `path:` is `/orders` and `/` (without a literal `*`) and `pathType:` is `Prefix`!

---

### Mission 1 — Wire Up Traefik Routing (`taskpulse-ingress`)

**Goal:** Create a `networking.k8s.io/v1` `Ingress` named `taskpulse-ingress` in namespace `ckad-m08` with `ingressClassName: traefik`, host `taskpulse.local`, routing `/api` (`Prefix`) → `api-svc:80` and `/` (`Prefix`) → `frontend-svc:80`.

#### Step 1: Confirm Traefik and Your Backend Services Are Ready
Quickly check the Traefik controller Pod and the exact names/ports of your Services in `ckad-m08`:

```bash
kubectl -n traefik get pods
kubectl -n ckad-m08 get svc
```

You should see Traefik `Running` in namespace `traefik`, plus `api-svc` (`80/TCP`) and `frontend-svc` (`80/TCP`) in `ckad-m08`.

#### Step 2: Generate and Inspect `taskpulse-ingress.yaml`
Generate the manifest with `kubectl create ingress --dry-run=client -o yaml` (or fill in `starter/ingress-todo.yaml`):

```bash
kubectl -n ckad-m08 create ingress taskpulse-ingress \
  --class=traefik \
  --rule="taskpulse.local/api*=api-svc:80" \
  --rule="taskpulse.local/*=frontend-svc:80" \
  --dry-run=client -o yaml > taskpulse-ingress.yaml

cat taskpulse-ingress.yaml
```

Verify that your `taskpulse-ingress.yaml` matches this exact structure:

```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: taskpulse-ingress
  namespace: ckad-m08
spec:
  ingressClassName: traefik
  rules:
    - host: taskpulse.local
      http:
        paths:
          - path: /api
            pathType: Prefix
            backend:
              service:
                name: api-svc
                port:
                  number: 80
          - path: /
            pathType: Prefix
            backend:
              service:
                name: frontend-svc
                port:
                  number: 80
```

#### Step 3: Apply and Test Both Routes Through Traefik (`127.0.0.1:8080`)
Apply your Ingress, describe it, and test both `/api` and `/` from your Ubuntu host:

```bash
kubectl apply -f taskpulse-ingress.yaml
kubectl -n ckad-m08 describe ingress taskpulse-ingress

curl -sf -H "Host: taskpulse.local" http://127.0.0.1:8080/api && echo ""
curl -sf -H "Host: taskpulse.local" http://127.0.0.1:8080/ | head -n 10
```

Expected output:
- `GET /api` returns TaskPulse JSON (`{"app": "taskpulse-api", "version": "2.0", "environment": "m08-zero-trust", ...}`).
- `GET /` returns the `Welcome to nginx!` HTML page.

One IP (`127.0.0.1`), one port (`8080`), one hostname (`taskpulse.local`)—and Traefik cleanly splits traffic between two completely different microservices!

> **When an Ingress Returns `404` on the Exam: 5-Point Triage + Checking Controller Logs**
> If you apply an `Ingress` and `curl` hands back `404 Not Found` (or `502`/`503`), don't guess randomly—run through these **5 exact checks** in order:
> 1. **`ingressClassName`:** Does `spec.ingressClassName` match an installed `IngressClass` (`kubectl get ingressclass`, e.g., `traefik` or `nginx`)? Leaving it blank or misspelling it means the controller ignores your Ingress completely!
> 2. **`host`:** Does `spec.rules[].host` match the `Host:` header you're sending (e.g., `curl -H "Host: taskpulse.local" ...`)? If the exam wants wildcard/any-host access, omit `host:`.
> 3. **`path` & `pathType`:** Check for accidental `pathType: Exact` (the classic missing-`*` CLI trap!), typos in `/api`, or missing leading `/`.
> 4. **Backend Service name & port:** Verify `backend.service.name` matches an existing Service in the **same namespace**, and `port.number` matches the Service's **`port`** (`80`), *not* the Pod's `containerPort` (`8080`)!
> 5. **Ready `EndpointSlices` behind the Service:** Even a perfect Ingress fails if the Service selector matches zero Ready Pods! Check with `kubectl -n <ns> get endpointslice -l kubernetes.io/service-name=<svc>` (or `kubectl -n <ns> describe svc <svc>`).
>
> **Pro Exam Tip — Read the Ingress Controller's Own Logs!**
> When `kubectl describe ingress` looks fine but traffic still fails, the controller Pod's logs tell you *why* it rejected a rule, missed a Service, or hit a rewrite/TLS error:
> ```bash
> # In this lab (Traefik):
> kubectl -n traefik logs deploy/traefik --tail=50
>
> # In exam clusters running NGINX Ingress Controller:
> kubectl -n ingress-nginx logs -l app.kubernetes.io/component=controller --tail=50
> ```

---

## Part 2: Keycard Doors in an Unlocked Building (`default-deny-all`) *(~25 min)*

> [!NOTE]
> **Vocabulary Box — New Terms Here**
> - **CNI Enforcement (Calico)** — Kubernetes does not enforce `NetworkPolicy` by itself; the CNI network plugin (**Calico** in this lab) watches `NetworkPolicy` objects and programs Linux firewall rules (`iptables` / `eBPF`) directly on each Pod's virtual network interface (`veth`). Without a policy-aware CNI, `NetworkPolicy` resources are silently ignored.
> - **`NetworkPolicy`** — A namespaced Pod-level L3/L4 firewall (`networking.k8s.io/v1`) controlling which Pods, namespaces, or IP blocks may send traffic to (`Ingress`) or receive traffic from (`Egress`) selected Pods.
> - **Default-Open vs. Default-Deny** — Kubernetes starts **default-open** (any Pod can talk to any Pod); the moment *any* `NetworkPolicy` selects a Pod for a direction, that direction flips to **default-deny** (everything blocked unless explicitly listed in an allow rule).
> - **`policyTypes` (`Ingress` vs. `Egress`)** — Declares which traffic direction(s) a policy governs: **`Ingress`** = *incoming* traffic entering the selected Pods; **`Egress`** = *outgoing* traffic leaving the selected Pods.
> - **Additive (Union / OR) Semantics** — `NetworkPolicy` has **no** "deny" rule syntax; when multiple policies select the same Pod, their allow lists combine with logical **OR**, and policy order never matters.
> - **`conntrack` (Stateful Connection Tracking)** — Linux's built-in stateful firewall tracker (like `iptables -m conntrack --ctstate ESTABLISHED,RELATED`): once a new connection is permitted, return/reply packets flow back automatically without needing a reverse policy.

### How It Works Under the Hood

Now let's stop `rogue`. Imagine namespace `ckad-m08` is an office building where **every room starts completely unlocked**—any Pod can walk into any room (`Ingress`) or walk out to anywhere (`Egress`).

A **`NetworkPolicy`** installs **keycard locks** enforced directly by **Calico** on each Pod's Linux network interface. Memorize these **5 Golden Rules**—every single `NetworkPolicy` question on the CKAD exam follows them without exception:

1. **Default-open until selected:** If zero `NetworkPolicy` objects select a Pod for a direction (`Ingress` or `Egress`), that direction stays 100% wide open.
2. **Independent `Ingress` and `Egress` isolation:** Isolating `Ingress` on a Pod does **not** touch its `Egress`, and vice versa. The moment *any* policy selects a Pod with `policyTypes: ["Ingress"]`, **all** incoming connections are blocked except those explicitly allowed. Same independently for `Egress`.
3. **Purely additive (union of allows):** You never write "deny" rules! You first isolate Pods with a `default-deny` policy (zero allow rules), and then add small, focused "allow" policies. When 3 policies select the same Pod, Calico unions (ORs) all their allow rules together. Order never matters.
4. **Two-way check for Pod-to-Pod traffic:** When Pod A connects to Pod B, and *both* have locks installed, **Pod A's `Egress` MUST allow reaching Pod B, AND Pod B's `Ingress` MUST allow receiving from Pod A.** If either side says no, Calico silently drops the packet!
5. **Stateful `conntrack` return paths:** Once Pod A is allowed to open a TCP connection to Pod B (say, HTTP `GET /`), Pod B's HTTP `200 OK` reply rides back automatically via Linux `conntrack`. You **never** need a separate rule for return traffic!

> **Exam Trap — Forgetting `policyTypes` Leaves the Back Door Wide Open!**
> If you omit `policyTypes`, Kubernetes automatically assumes `["Ingress"]` ONLY (it only adds `Egress` automatically when an `egress:` block is present). Always write `policyTypes` explicitly!
>
> ```yaml
> # ❌ Broken default-deny (omits policyTypes -> locks Ingress ONLY; Egress stays wide open!)
> spec:
>   podSelector: {}
>
> # ✅ Fixed default-deny (explicitly locks BOTH Ingress AND Egress!)
> spec:
>   podSelector: {}
>   policyTypes:
>     - Ingress
>     - Egress
> ```

---

### Worked Example — Anatomy of a `default-deny-all` NetworkPolicy

Here is a complete `default-deny-all` policy for a fictional `payments` namespace—notice it is only 10 lines long:

```yaml
apiVersion: networking.k8s.io/v1  # <-- Same API group as Ingress
kind: NetworkPolicy
metadata:
  name: default-deny-all
  namespace: payments             # <-- NetworkPolicies are ALWAYS namespaced!
spec:
  podSelector: {}                 # <-- Empty {} means "select EVERY Pod in namespace 'payments'"
  policyTypes:
    - Ingress                     # <-- Lock incoming traffic (no `ingress:` block = allow NOTHING)
    - Egress                      # <-- Lock outgoing traffic (no `egress:` block = allow NOTHING)
```

---

### Mission 2 — Slam Every Door Shut (`default-deny-all`)

**Goal:** Create a `NetworkPolicy` named `default-deny-all` in namespace `ckad-m08` that selects all Pods (`podSelector: {}`) and isolates both `Ingress` and `Egress` with zero allow rules.

#### Step 1: Write `netpol-default-deny.yaml`
Create `netpol-default-deny.yaml` (or work directly inside `starter/netpol-todo.yaml` Task 2 if you prefer keeping all 5 policies in one file):

```bash
cat <<'EOF' > netpol-default-deny.yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny-all
  namespace: ckad-m08
spec:
  podSelector: {}
  policyTypes:
    - Ingress
    - Egress
EOF
```

#### Step 2: Apply the Policy
```bash
kubectl apply -f netpol-default-deny.yaml
kubectl -n ckad-m08 describe netpol default-deny-all
```

In `describe netpol`, verify you see `PodSelector: <none>` (meaning all Pods), `Allowing ingress traffic: <none> (Selected pods are isolated for ingress connectivity)`, and `Allowing egress traffic: <none> (Selected pods are isolated for egress connectivity)`.

#### Step 3: Before You Run It — Predict!

You're about to test `rogue`, `tester`, and `curl` through Traefik right after applying `default-deny-all`.

**Pause and predict:** When you run `wget -T 2 http://api-svc.ckad-m08.svc.cluster.local/`, will it fail **instantly** with `Connection refused`, or will it **hang for 2 seconds** until timeout? *Why?*

Test it now and watch Calico drop every packet silently:

```bash
kubectl -n ckad-m08 exec rogue  -- wget -T 2 -qO- http://api-svc.ckad-m08.svc.cluster.local/ || echo "BLOCKED (expected!)"
kubectl -n ckad-m08 exec tester -- wget -T 2 -qO- http://api-svc.ckad-m08.svc.cluster.local/ || echo "BLOCKED (expected!)"
curl -m 3 -H "Host: taskpulse.local" http://127.0.0.1:8080/api || echo "BLOCKED (expected!)"
```

It hung until timeout! Unlike a closed port (`Connection refused`, where the target kernel sends back a TCP `RST`), firewalls like Calico silently **`DROP`** unauthorized packets so attackers can't scan open ports—and notice that `tester`'s very first **DNS query** was dropped before HTTP even started!

---

## Part 3: Reconnecting the Phonebook (`allow-dns-egress`) *(~20 min)*

> [!NOTE]
> **Vocabulary Box — New Terms Here**
> - **CoreDNS Port 53 (UDP & TCP)** — The standard DNS port used by CoreDNS in namespace `kube-system`; locking down `Egress` immediately breaks all hostname lookups until you allow both **UDP 53** (normal DNS queries) and **TCP 53** (large DNS responses/zone transfers).
> - **`namespaceSelector`** — A `NetworkPolicy` peer selector that matches *all Pods* living inside any namespace carrying the specified namespace labels.
> - **`kubernetes.io/metadata.name`** — An automatic, immutable label Kubernetes stamps onto every namespace (matching the namespace's own name, such as `kube-system` or `traefik`) so `namespaceSelector` can target any namespace reliably without manual labeling.

### How It Works Under the Hood

**Wait—why did DNS break the instant we added `default-deny-all`?**
Remember from Module 07 that CoreDNS is just another Pod running in namespace **`kube-system`** (behind `10.96.0.10:53`). Before `tester` can even think about opening a TCP socket to `api-svc`, its C library sends a **UDP port 53** (or **TCP port 53**) packet *out* of the Pod to CoreDNS to translate `api-svc.ckad-m08.svc.cluster.local` into an IP address!

When `default-deny-all` locked `Egress` on every Pod in `ckad-m08`, it severed the phone line to CoreDNS. That's why in every real zero-trust namespace, the **very first allow policy** you add right after `default-deny-all` is **`allow-dns-egress`**.

Because Kubernetes automatically labels every namespace with **`kubernetes.io/metadata.name: <namespace-name>`**, we can cleanly permit outbound UDP 53 + TCP 53 exclusively to namespace `kube-system` without opening any other egress traffic.

---

### Worked Example — Anatomy of `allow-dns-egress`

Here is a complete annotated `allow-dns-egress` policy for our fictional `payments` namespace:

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-dns-egress
  namespace: payments
spec:
  podSelector: {}                              # <-- Applies to ALL Pods in 'payments'
  policyTypes:
    - Egress                                   # <-- Only adds Egress allow rules (does NOT loosen Ingress!)
  egress:
    - to:
        - namespaceSelector:                   # <-- Destination must live in a matching namespace
            matchLabels:
              kubernetes.io/metadata.name: kube-system   # <-- Built-in immutable label on kube-system!
      ports:
        - protocol: UDP                        # <-- Standard DNS queries
          port: 53
        - protocol: TCP                        # <-- Large DNS answers (>512 bytes) / fallback
          port: 53
```

---

### Mission 3 — Punch One Hole for CoreDNS (`allow-dns-egress`)

**Goal:** Create a `NetworkPolicy` named `allow-dns-egress` in namespace `ckad-m08` allowing all Pods (`podSelector: {}`) `Egress` on **both `UDP 53` and `TCP 53`** to namespace `kube-system`.

#### Step 1: Write `netpol-allow-dns.yaml`
```bash
cat <<'EOF' > netpol-allow-dns.yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-dns-egress
  namespace: ckad-m08
spec:
  podSelector: {}
  policyTypes:
    - Egress
  egress:
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: kube-system
      ports:
        - protocol: UDP
          port: 53
        - protocol: TCP
          port: 53
EOF
```

#### Step 2: Apply and Inspect
```bash
kubectl apply -f netpol-allow-dns.yaml
kubectl -n ckad-m08 describe netpol allow-dns-egress
```

#### Step 3: Watch DNS Snap Back to Life While HTTP Stays Locked Down
Run both `nslookup` and `wget` from `tester`:

```bash
kubectl -n ckad-m08 exec tester -- nslookup api-svc.ckad-m08.svc.cluster.local
kubectl -n ckad-m08 exec tester -- wget -T 2 -qO- http://api-svc.ckad-m08.svc.cluster.local/ || echo "HTTP still blocked (expected!)"
```

Expected output:
- `nslookup` resolves `api-svc.ckad-m08.svc.cluster.local` instantly!
- `wget` still times out (`HTTP still blocked (expected!)`)—because Calico merged `allow-dns-egress` additively with `default-deny-all`, opening *only* port 53 to `kube-system`.

---

## Part 4: Zero-Trust Keycards (And the Two Biggest CKAD Traps!) *(~40 min)*

> [!NOTE]
> **Vocabulary Box — New Terms Here**
> - **`podSelector`** — Matches Pods by their labels inside the *same* namespace as the `NetworkPolicy` (both at the top level `spec.podSelector` to pick *which Pods are protected*, and inside `from:` / `to:` to pick *which peer Pods are allowed*).
> - **YAML List Dash (`-`) AND vs. OR** — Inside `from:` or `to:`, placing `podSelector` and `namespaceSelector` under **one `-` dash** means logical **AND** (matching Pod *inside* that namespace); placing them under **two separate `-` dashes** means logical **OR** (either selector matches!).
> - **Post-DNAT Container Port** — `kube-proxy` rewrites (DNATs) a Service's virtual port (`80`) into the Pod's actual `containerPort` (`8080`) *before* packets hit Calico's firewall on the Pod's `veth` interface—so `NetworkPolicy` `ports:` must ALWAYS specify the **Pod's `containerPort` (`8080`)**, never Service port `80`!

### How It Works Under the Hood

Let's map out the exact minimal traffic matrix we need in `ckad-m08`—leaving `rogue` (`role=rogue`) permanently locked out in the hallway:

```text
  Traefik (ns=traefik)       ──[TCP 80]───► frontend (role=frontend)  [Needs: Ingress on frontend]
  Traefik (ns=traefik)       ──[TCP 8080]─► api (role=api)            [Needs: Ingress on api]
  tester / frontend (role=frontend) ──[TCP 8080]─► api (role=api)     [Needs: Egress on frontend + Ingress on api!]
  rogue (role=rogue)         ──[BLOCKED]──X api (role=api)
```

*(Why doesn't Traefik need an Egress policy? Because Traefik runs in namespace `traefik`, where no `default-deny` policy exists—so Traefik's Egress is default-open! Meanwhile, `tester` carries the label `role=frontend` inside `ckad-m08`, so policies selecting `role=frontend` govern both `frontend` Pods and `tester`.)*

Before writing YAML, burn these **two legendary CKAD traps** into muscle memory:

#### Trap 1: The Infamous Single YAML Dash (`-`) — AND vs. OR!

In `allow-to-api`, we want `api` Pods to accept traffic from `(Pods with role=frontend in ckad-m08)` **OR** `(any Pod in namespace traefik)`. Look at how **one missing `-` character** completely flips the meaning:

```yaml
# ❌ Broken (ONE `-` list item = logical AND!)
# Reads as: "Pods labeled role=frontend INSIDE namespace traefik" -> matches ZERO Pods!
from:
  - podSelector:
      matchLabels:
        role: frontend
    namespaceSelector:
      matchLabels:
        kubernetes.io/metadata.name: traefik

# ✅ Fixed (TWO `-` list items = logical OR!)
# Reads as: "(role=frontend in THIS namespace) OR (any Pod in namespace traefik)"
from:
  - podSelector:
      matchLabels:
        role: frontend
  - namespaceSelector:
      matchLabels:
        kubernetes.io/metadata.name: traefik
```

**Memory trick:** Count the `-` dashes directly under `from:` (or `to:`). **Each `-` is an OR branch**; keys indented together under the *same* `-` are **AND-ed** together!

#### Trap 2: Why `NetworkPolicy` Uses Container Port `8080`, NOT Service Port `80`!

Trace a packet from `tester` to `api-svc:80`:
```text
tester Pod ──► 10.96.x.y : 80 (api-svc)
                   │
                   ▼  kube-proxy DNAT rewrites destination BEFORE Pod interface!
              192.168.x.y : 8080 (api Pod)
                   │
                   ▼  Calico firewall inspects packet here -> sees port 8080!
```

If you write `port: 80` inside `allow-to-api` or `allow-frontend-egress`, Calico sees the post-DNAT packet heading for port **`8080`**, doesn't see `8080` on the allow list, and **silently drops every packet**!
Always use the **Pod's `containerPort`**:
- `api` Pods listen on **`8080`** → `allow-to-api` and `allow-frontend-egress` use **`port: 8080`**.
- `frontend` Pods (`nginx`) listen on **`80`** → `allow-ingress-to-frontend` uses **`port: 80`**.

---

### Worked Example — Multi-Source `Ingress` Policy (OR Syntax)

Study this complete annotated example for a fictional `orders` service (listening on `containerPort: 5000`) allowing traffic from `role=checkout` **OR** namespace `ingress-nginx`:

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-to-orders
  namespace: retail
spec:
  podSelector:                        # <-- Step 1: WHICH Pods are we protecting?
    matchLabels:
      role: orders
  policyTypes:                        # <-- Step 2: WHICH direction?
    - Ingress
  ingress:                            # <-- Step 3: WHO is allowed in, and on WHICH containerPort?
    - from:
        - podSelector:                # <-- Dash #1 (OR branch 1): role=checkout in 'retail'
            matchLabels:
              role: checkout
        - namespaceSelector:          # <-- Dash #2 (OR branch 2): any Pod in 'ingress-nginx'
            matchLabels:
              kubernetes.io/metadata.name: ingress-nginx
      ports:
        - protocol: TCP
          port: 5000                  # <-- Container port of 'orders', NOT Service port 80!
```

---

### Before You Run It — Predict!

In Step 1 below, you'll apply **`allow-to-api`** (allowing Ingress to `role=api` from `role=frontend` OR namespace `traefik` on TCP `8080`), **before** applying `allow-frontend-egress`.

**Pause and predict:** Right after applying `allow-to-api` alone:
1. Will `curl -H "Host: taskpulse.local" http://127.0.0.1:8080/api` (from Traefik) succeed yet?
2. Will `tester` (`role=frontend` in `ckad-m08`) → `api-svc` succeed yet? *Why or why not?*

Let's test your prediction live in Step 1!

---

### Mission 4 — Issue the Three Minimal Keycards

**Goal:** Create `allow-to-api`, `allow-frontend-egress`, and `allow-ingress-to-frontend` in namespace `ckad-m08` so Traefik reaches both `/` and `/api`, `tester` reaches `api-svc`, and `rogue` stays completely blocked.

#### Step 1 (Full Guided Walkthrough) — Create `allow-to-api`

1. Write `netpol-allow-to-api.yaml` (making sure there are **two separate `-` dashes** under `from:` and `port: 8080`!):
   ```bash
   cat <<'EOF' > netpol-allow-to-api.yaml
   apiVersion: networking.k8s.io/v1
   kind: NetworkPolicy
   metadata:
     name: allow-to-api
     namespace: ckad-m08
   spec:
     podSelector:
       matchLabels:
         role: api
     policyTypes:
       - Ingress
     ingress:
       - from:
           - podSelector:
               matchLabels:
                 role: frontend
           - namespaceSelector:
               matchLabels:
                 kubernetes.io/metadata.name: traefik
         ports:
           - protocol: TCP
             port: 8080
   EOF
   ```

2. Apply it and **always verify your AND vs. OR syntax using `kubectl describe netpol`**:
   ```bash
   kubectl apply -f netpol-allow-to-api.yaml
   kubectl -n ckad-m08 describe netpol allow-to-api
   ```
   Look at the `From:` section in `describe netpol`:
   ```text
   Allowing ingress traffic:
     To Port: 8080/TCP
     From:
       PodSelector: role=frontend
     From:
       NamespaceSelector: kubernetes.io/metadata.name=traefik
   ```
   See **two separate `From:` blocks**? That confirms Kubernetes parsed it as logical **OR**! (If it were accidentally AND, both selectors would be crammed under a single `From:` block.)

3. Now test your earlier prediction!
   ```bash
   curl -sf -m 3 -H "Host: taskpulse.local" http://127.0.0.1:8080/api && echo ""
   kubectl -n ckad-m08 exec tester -- wget -T 2 -qO- http://api-svc.ckad-m08.svc.cluster.local/ || echo "tester STILL BLOCKED on Egress (expected!)"
   ```
   Aha! Traefik → `/api` works immediately (because Traefik lives in namespace `traefik`, which has no Egress deny), while `tester` is **still blocked** because `default-deny-all` still locks `tester`'s own Egress door!

#### Step 2 (Your Turn — Small Guided Tweak!) — Create `allow-frontend-egress`

Now unlock the exit door for `role=frontend` Pods (covering both `frontend` and `tester`) so they can talk **only** to `role=api` Pods on TCP `8080`:

- **File:** `netpol-allow-frontend-egress.yaml` (or Task 4b in `starter/netpol-todo.yaml`)
- **Name / Namespace:** `allow-frontend-egress` in `ckad-m08`
- **`spec.podSelector.matchLabels`:** `role: frontend`
- **`spec.policyTypes`:** `["Egress"]`
- **`spec.egress`:** one rule with `to:` → `- podSelector.matchLabels: { role: api }` and `ports:` → `protocol: TCP`, `port: 8080`.

Write and apply `netpol-allow-frontend-egress.yaml` now!

<details>
<summary>Check your YAML for allow-frontend-egress</summary>

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-frontend-egress
  namespace: ckad-m08
spec:
  podSelector:
    matchLabels:
      role: frontend
  policyTypes:
    - Egress
  egress:
    - to:
        - podSelector:
            matchLabels:
              role: api
      ports:
        - protocol: TCP
          port: 8080
```

Apply with: `kubectl apply -f netpol-allow-frontend-egress.yaml`

</details>

Test `tester` vs. `rogue` immediately after applying:
```bash
kubectl -n ckad-m08 exec tester -- wget -T 3 -qO- http://api-svc.ckad-m08.svc.cluster.local/ && echo ""
kubectl -n ckad-m08 exec rogue  -- wget -T 2 -qO- http://api-svc.ckad-m08.svc.cluster.local/ || echo "rogue STILL BLOCKED (expected!)"
```

`tester` now succeeds instantly (both `tester` Egress AND `api` Ingress permit TCP `8080`), while `rogue` hits a brick wall!

#### Step 3 (Your Turn — Small Guided Tweak!) — Create `allow-ingress-to-frontend`

One last keycard: right now `curl -H "Host: taskpulse.local" http://127.0.0.1:8080/` still fails because `default-deny-all` blocks Ingress into `frontend`! Create `allow-ingress-to-frontend`:

- **File:** `netpol-allow-ingress-to-frontend.yaml` (or Task 4c in `starter/netpol-todo.yaml`)
- **Name / Namespace:** `allow-ingress-to-frontend` in `ckad-m08`
- **`spec.podSelector.matchLabels`:** `role: frontend`
- **`spec.policyTypes`:** `["Ingress"]`
- **`spec.ingress`:** one rule with `from:` → `- namespaceSelector.matchLabels: { kubernetes.io/metadata.name: traefik }` and `ports:` → `protocol: TCP`, `port: 80` (why `80`? Because `nginx` inside `frontend` listens on `containerPort: 80`!).

Write and apply `netpol-allow-ingress-to-frontend.yaml` now!

<details>
<summary>Check your YAML for allow-ingress-to-frontend</summary>

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-ingress-to-frontend
  namespace: ckad-m08
spec:
  podSelector:
    matchLabels:
      role: frontend
  policyTypes:
    - Ingress
  ingress:
    - from:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: traefik
      ports:
        - protocol: TCP
          port: 80
```

Apply with: `kubectl apply -f netpol-allow-ingress-to-frontend.yaml`

</details>

#### Step 4: Watch the Full Zero-Trust Proof Live
Run all four end-to-end tests—legitimate traffic flows cleanly and `rogue` is locked out by Calico:

```bash
kubectl -n ckad-m08 get netpol

# 1. Both Traefik Ingress routes must succeed:
curl -sf -H "Host: taskpulse.local" http://127.0.0.1:8080/api && echo ""
curl -sf -H "Host: taskpulse.local" http://127.0.0.1:8080/ | grep -i nginx

# 2. tester (role=frontend) MUST reach api-svc:
kubectl -n ckad-m08 exec tester -- wget -T 3 -qO- http://api-svc.ckad-m08.svc.cluster.local/ && echo ""

# 3. rogue (role=rogue) MUST BE BLOCKED by Calico:
kubectl -n ckad-m08 exec rogue -- wget -T 3 -qO- http://api-svc.ckad-m08.svc.cluster.local/ && echo "UNEXPECTED SUCCESS!" || echo "BLOCKED BY CALICO (PASS!)"
```

### Bonus Selector: Filtering External IP Ranges With `ipBlock` (`cidr` & `except`)

So far you used `podSelector` and `namespaceSelector` to match Pods inside the cluster. What if an exam question asks you to allow traffic to an **external database, corporate subnet, or SaaS IP range** (something that isn't a Kubernetes Pod at all)? That's what **`ipBlock`** is for!

> [!NOTE]
> **Vocabulary Box — `ipBlock` Terms**
> - **`ipBlock`** — A `NetworkPolicy` peer selector (used under `ingress[].from` or `egress[].to`) that matches traffic by raw IP address range rather than Pod or Namespace labels (best for external/non-Pod IPs, since Pod IPs change on restart).
> - **`CIDR`** — *Classless Inter-Domain Routing* notation describing an IP address range, such as `10.20.0.0/16` (the whole `10.20.*.*` subnet) or `203.0.113.10/32` (one single IP address).
> - **`except`** — An optional list of narrower CIDR sub-ranges carved *out* (excluded) from the broader `cidr` block.

Here is a complete, annotated egress rule allowing `role=api` Pods to reach **`10.20.0.0/16`** **except** **`10.20.5.0/24`** on TCP **`443`**:

```yaml
  egress:
    - to:
        - ipBlock:                     # <-- Matches external IP ranges (NOT Pod labels)
            cidr: 10.20.0.0/16         # <-- Allow all of 10.20.0.0 - 10.20.255.255...
            except:
              - 10.20.5.0/24           # <-- ...EXCEPT carve out 10.20.5.0 - 10.20.5.255!
      ports:
        - protocol: TCP
          port: 443                    # <-- Restrict to HTTPS (TCP 443) only
```

*(Note: Never combine `ipBlock` with `podSelector` or `namespaceSelector` under the **same** `-` dash — put `ipBlock` under its own separate `-` dash as an OR branch!)*

---

## Verify & Lock It In *(~10 min)*

Run the automated verifier to confirm Traefik L7 routing and live Calico packet enforcement:

```bash
./verify.sh
```

Wait for every check to print `[PASS]`, then inspect `solution/solution.md` to compare your manifests.

### Teach It Back (Active Recall)

Explain these four scenarios out loud before opening the answers:

1. **You wrote an `allow-to-api` rule with `podSelector: {role: frontend}` and `namespaceSelector: {kubernetes.io/metadata.name: traefik}` indented under a *single* `-` dash. Both Traefik AND `tester` are suddenly blocked. Why?**
   <details>
   <summary>Check your explanation</summary>
   Putting both selectors under one <code>-</code> dash creates a logical <strong>AND</strong>: only Pods labeled <code>role=frontend</code> <em>inside</em> namespace <code>traefik</code> match—which is nobody! Putting them under two separate <code>-</code> dashes makes it a logical <strong>OR</strong>.
   </details>

2. **`tester` curls `http://api-svc:80` and hangs, even though `allow-to-api` and `allow-frontend-egress` both allow TCP port `80` and DNS works. What single number is wrong?**
   <details>
   <summary>Check your explanation</summary>
   The port number! Calico evaluates NetworkPolicies on the Pod interface <em>after</em> <code>kube-proxy</code> DNATs Service port <code>80</code> to container port <code>8080</code>. Both policies must specify TCP port <code>8080</code>.
   </details>

3. **You add a `default-deny-all` policy with `podSelector: {}` and forget to include `policyTypes: [Ingress, Egress]`. Which direction is actually protected?**
   <details>
   <summary>Check your explanation</summary>
   Only <strong>Ingress</strong>! Without <code>policyTypes</code>, Kubernetes defaults to <code>["Ingress"]</code> (and only adds <code>Egress</code> automatically if an <code>egress:</code> block is present), leaving outbound traffic wide open.
   </details>

4. **An Ingress defines `Prefix` rules for `/` → `frontend-svc` and `/api` → `api-svc` on the same host. Where does `GET /api/tasks` go—and what about `GET /apiv2`?**
   <details>
   <summary>Check your explanation</summary>
   <code>GET /api/tasks</code> goes to <code>api-svc</code> because longest matching path wins. <code>GET /apiv2</code> goes to <code>frontend-svc</code> because <code>Prefix</code> matching splits on <code>/</code> boundaries (so <code>/api</code> does not match <code>/apiv2</code>).
   </details>

---

**Up Next → Module 09:** TaskPulse is exposed and locked down—now your team needs to ship it cleanly to `dev`, `staging`, and `prod` without copy-pasting YAML everywhere. Next, you'll package TaskPulse with **Helm** and layer multi-environment configs with **Kustomize**.
