# Module 08 — Ingress Routing & Zero-Trust NetworkPolicies (Calico)

> *CKAD Focus: Services & Networking (20% of the exam) — `networking.k8s.io/v1` Ingress routing & live CNI-enforced NetworkPolicies.*
> *Need a refresher on an earlier term? Check the [Plain-English Glossary](../../docs/glossary.md).*

---

## The Problem Today

In Module 07, you gave TaskPulse stable internal Services and proved CoreDNS works across namespaces. There are just two big problems standing between you and production:

1. **The front door is messy.** TaskPulse now has both a `frontend` (`nginx`) and an `api` (`taskpulse-api`), and you don't want users typing ugly port numbers like `:30090` to reach different microservices. You want one clean URL—`taskpulse.local`—that routes `/api` to the backend and `/` to the frontend.
2. **Every door inside the building is wide open.** Right now, a compromised Pod named `rogue` is sitting right inside namespace `ckad-m08`—and because Kubernetes networking is default-open, `rogue` can freely call `api-svc` and read your API!

Today you'll hire a smart hotel concierge (**Traefik Ingress**) for the front door, then lock down the entire building with real **Calico NetworkPolicy** keycard doors and prove `rogue` gets slammed shut in real time.

### First: Set the Stage & Witness the Wide-Open Network

Seed namespace `ckad-m08` with `frontend`, `api`, `tester` (`role=frontend`), and `rogue` (`role=rogue`):

```bash
cd ~/ckad-lab/modules/08-ingress-and-networkpolicy
./setup.sh
```

See the security hole with your own eyes before we fix anything:

```bash
kubectl -n ckad-m08 get deploy,pods,svc --show-labels
kubectl -n ckad-m08 exec tester -- wget -T 3 -qO- http://api-svc.ckad-m08.svc.cluster.local/
kubectl -n ckad-m08 exec rogue  -- wget -T 3 -qO- http://api-svc.ckad-m08.svc.cluster.local/
```

Both `tester` **and** `rogue` walked straight into `api-svc`. Let's put a concierge at the entrance first, then bolt every internal door.

---

## Part 1: The Smart Hotel Concierge (Layer 7 `Ingress`)

> [!NOTE]
> **Vocabulary Box — New Terms Here**
> - **Layer 4 (L4 — TCP/UDP) vs. Layer 7 (L7 — HTTP/HTTPS)** — Network layers: **L4** (`Service`) only sees IP addresses and port numbers, while **L7** (`Ingress`) understands HTTP hostnames, URL paths, and headers.
> - **`Ingress`** — A Kubernetes YAML object (`networking.k8s.io/v1`) defining L7 HTTP/HTTPS routing rules (for example, sending `/api` to `api-svc` and `/` to `frontend-svc`).
> - **Ingress Controller (Traefik)** — The reverse-proxy Pod running in the cluster that reads `Ingress` rules and routes live traffic; without a controller (**Traefik** here), an `Ingress` object does nothing.
> - **`ingressClassName`** — A field on your `Ingress` (here `traefik`) telling Kubernetes *which* Ingress Controller should enforce those rules.
> - **HTTP `Host` Header** — Metadata sent by browsers (or `curl -H "Host: taskpulse.local"`) naming the website domain requested, allowing one IP/port to serve multiple apps.
> - **`pathType` (`Prefix` vs. `Exact`)** — Controls URL path matching: `Prefix` matches whole `/`-separated segments (`/api` matches `/api/tasks`, not `/apiv2`), while `Exact` matches character-for-character only.
> - **TLS Termination** — Decrypting incoming HTTPS traffic at the Ingress Controller using a certificate stored in a `kubernetes.io/tls` Secret, then forwarding plain HTTP to backend Pods.
> - **Gateway API (`Gateway` / `HTTPRoute`)** — The modern evolution of `Ingress` (`gateway.networking.k8s.io/v1`) that splits cluster infrastructure (`GatewayClass`/`Gateway`) from app routing (`HTTPRoute`) with native header matching and canary weights.

Services operate at **Layer 4 (TCP/UDP)**—they only see IP addresses and port numbers, so they have no idea what HTTP `Host` header or URL path a browser asked for.

An **`Ingress`** (`networking.k8s.io/v1`) is a set of **Layer 7 (HTTP/HTTPS)** instructions for a smart hotel concierge—the **Ingress Controller**—standing at the front door. In our cluster, **Traefik** is that concierge (running in namespace `traefik` and wired to `http://127.0.0.1:8080` on your host). When a guest arrives asking for `Host: taskpulse.local`, Traefik reads the URL path and escorts `/api` straight to `api-svc` and `/` to `frontend-svc` (longest matching path wins!).

```mermaid
flowchart LR
    Guest["Host curl<br/>Host: taskpulse.local<br/>http://127.0.0.1:8080"] --> Concierge["Traefik Ingress Controller<br/>(namespace: traefik)"]
    Concierge -->|"Path /api (Prefix)<br/>backend: api-svc:80"| Api["api Pods (role=api)<br/>containerPort 8080"]
    Concierge -->|"Path / (Prefix)<br/>backend: frontend-svc:80"| Fe["frontend Pod (role=frontend)<br/>containerPort 80"]
```

Two quick CKAD details to keep in your back pocket:
- **`pathType`**: `Prefix` matches clean `/`-delimited path prefixes (`/api` matches `/api` and `/api/tasks`, but *not* `/apiv2`); `Exact` matches character-for-character only.
- **TLS & Gateway API**: To terminate HTTPS at the concierge, you reference a `kubernetes.io/tls` Secret under `spec.tls`. And if the exam mentions **Gateway API** (`gateway.networking.k8s.io/v1`), remember it's the modern evolution of Ingress that splits infra (`GatewayClass` / `Gateway`) from app routing (`HTTPRoute`) with native canary weights and header matching.

### Mission 1 — Wire Up Traefik Routing (`taskpulse-ingress`)

Create a `networking.k8s.io/v1` `Ingress` in namespace `ckad-m08`:

- **Name:** `taskpulse-ingress`
- **`ingressClassName`:** `traefik` (without this, Traefik ignores your rules!)
- **Host:** `taskpulse.local`
- **Paths:**
  - `/api` (`pathType: Prefix`) → backend Service `api-svc` on port `80`
  - `/` (`pathType: Prefix`) → backend Service `frontend-svc` on port `80`

<details>
<summary>Stuck? Open a nudge</summary>

Check the exact nesting with `kubectl explain ingress.spec.rules.http.paths`, fill in `starter/ingress-todo.yaml`, or generate a clean starting manifest in one shot:

```bash
kubectl -n ckad-m08 create ingress taskpulse-ingress \
  --class=traefik \
  --rule="taskpulse.local/api*=api-svc:80" \
  --rule="taskpulse.local/*=frontend-svc:80" \
  --dry-run=client -o yaml
```

Watch the `*` trick in `--rule`: without `*`, `kubectl create ingress` defaults to `pathType: Exact` instead of `Prefix`! Double-check that both paths show `pathType: Prefix` before applying.

</details>

### Watch What's Happening Under the Hood

Test both doors through Traefik on `127.0.0.1:8080`:

```bash
kubectl -n ckad-m08 describe ingress taskpulse-ingress
curl -sf -H "Host: taskpulse.local" http://127.0.0.1:8080/api && echo ""
curl -sf -H "Host: taskpulse.local" http://127.0.0.1:8080/ | head -n 10
```

One hostname, one port—yet `/api` hands back TaskPulse JSON while `/` serves the `nginx` welcome page!

---

## Part 2: Keycard Doors in an Unlocked Building (`default-deny-all`)

> [!NOTE]
> **Vocabulary Box — New Terms Here**
> - **CNI (Container Network Interface — Calico)** — The cluster network plugin that gives Pods IP addresses and actually enforces firewall rules; without a policy-aware CNI like **Calico**, `NetworkPolicy` objects are silently ignored.
> - **`NetworkPolicy`** — A namespaced Pod-level firewall (`networking.k8s.io/v1`) controlling which Pods or namespaces are allowed to talk to selected Pods.
> - **Default-Open vs. Default-Deny** — Kubernetes starts **default-open** (every Pod can talk freely); the instant *any* `NetworkPolicy` selects a Pod for a direction, that direction flips to **default-deny** (everything blocked unless explicitly allowed).
> - **`policyTypes` (`Ingress` vs. `Egress`)** — Which traffic direction(s) a policy locks down: **`Ingress`** governs *incoming* connections to the selected Pods, and **`Egress`** governs *outgoing* connections leaving them.
> - **Additive (Union) Rules** — `NetworkPolicy` has no "deny" syntax; when multiple policies select the same Pod, their allow lists combine with logical **OR** (order never matters).
> - **`conntrack` (Stateful Replies)** — Linux's built-in connection tracker that remembers permitted connections and automatically lets return/reply packets flow back without needing a separate reverse rule.

Now let's stop `rogue`. Imagine `ckad-m08` is an office building where **every door starts completely unlocked**—any Pod can walk into any room (`Ingress`) or walk out to anywhere (`Egress`).

A **`NetworkPolicy`** (`networking.k8s.io/v1`) installs **keycard locks** enforced directly by our CNI (**Calico**). Memorize how these locks behave:

1. **Unlocked until selected:** If no NetworkPolicy selects a Pod for a direction, that direction stays 100% open.
2. **One lock flips the room to default-deny:** The *second* any policy selects a Pod with `policyTypes: ["Ingress"]`, **all** incoming traffic is blocked unless explicitly listed on an allow list. Same independently for `Egress`.
3. **Purely additive (union of allows):** There is no "deny" rule syntax—multiple policies selecting the same Pod are OR'd together, and order never matters.
4. **Two-way check, automatic replies:** If both Pods have locks, the **source** must allow `Egress` **AND** the **destination** must allow `Ingress`. Once a TCP connection is allowed, return packets automatically glide back via Linux `conntrack`.

> **Exam Trap — Forgetting `policyTypes` leaves the back door wide open!**
> ```yaml
> ❌ Broken default-deny (omits policyTypes -> Kubernetes defaults to Ingress ONLY; Egress stays wide open!)
> spec:
>   podSelector: {}
>
> ✅ Fixed default-deny (locks BOTH doors!)
> spec:
>   podSelector: {}
>   policyTypes:
>     - Ingress
>     - Egress
> ```

### Mission 2 — Slam Every Door Shut (`default-deny-all`)

Create a `NetworkPolicy` in namespace `ckad-m08`:

- **Name:** `default-deny-all`
- **Target Pods:** All Pods in `ckad-m08` (`podSelector: {}`)
- **`policyTypes`:** Both `Ingress` and `Egress`
- **Allow rules:** None (omit `ingress:` and `egress:` completely)

<details>
<summary>Stuck? Open a nudge</summary>

Check `kubectl explain networkpolicy.spec` or complete the Task 2 block in `starter/netpol-todo.yaml`. It's only ~10 lines of YAML!

</details>

### Before You Run It — Predict!

You're about to test `rogue`, `tester`, and `curl` through Traefik right after applying `default-deny-all`.

**Pause and predict:** When you run `wget -T 2 http://api-svc.ckad-m08.svc.cluster.local/`, will it fail **instantly** with `Connection refused`, or will it **hang for 2 seconds** until timeout? *Why?*

Test it now and watch Calico drop every packet silently:

```bash
kubectl -n ckad-m08 exec rogue  -- wget -T 2 -qO- http://api-svc.ckad-m08.svc.cluster.local/ || echo "BLOCKED (expected!)"
kubectl -n ckad-m08 exec tester -- wget -T 2 -qO- http://api-svc.ckad-m08.svc.cluster.local/ || echo "BLOCKED (expected!)"
curl -m 3 -H "Host: taskpulse.local" http://127.0.0.1:8080/api || echo "BLOCKED (expected!)"
```

It hung until timeout! Firewalls like Calico silently **DROP** unauthorized packets instead of politely replying with TCP `RST` (`Connection refused`)—and in fact, `tester`'s very first UDP packet to CoreDNS was dropped before HTTP even started!

---

## Part 3: Reconnecting the Phonebook (`allow-dns-egress`)

> [!NOTE]
> **Vocabulary Box — New Terms Here**
> - **CoreDNS Port 53 (UDP & TCP)** — The standard DNS port used by CoreDNS in `kube-system`; locking down `Egress` breaks name lookups until you allow both **UDP 53** (standard queries) and **TCP 53** (large DNS responses).
> - **`namespaceSelector`** — A `NetworkPolicy` peer selector that allows traffic to or from *all Pods* inside any namespace carrying matching labels.
> - **`kubernetes.io/metadata.name`** — An immutable label Kubernetes automatically puts on every namespace (matching the namespace's own name, such as `kube-system` or `traefik`) so `namespaceSelector` can target it reliably.

> **Wait—why did DNS break the moment we added a default-deny Egress policy?**
> Because CoreDNS is just another Pod running in namespace `kube-system`! Before `tester` can even try to open a TCP connection to `api-svc`, it has to send a **UDP (or TCP) port 53** query *out* of the Pod to CoreDNS. When you locked Egress on every Pod in `ckad-m08`, you cut the phone line to the office phonebook!

Since Kubernetes 1.21+, every namespace automatically carries an immutable label: **`kubernetes.io/metadata.name: <namespace>`**. That means you can cleanly point a `namespaceSelector` at `kube-system` without labeling anything by hand.

### Mission 3 — Punch One Hole for CoreDNS (`allow-dns-egress`)

Create a `NetworkPolicy` in namespace `ckad-m08`:

- **Name:** `allow-dns-egress`
- **Target Pods:** All Pods in `ckad-m08` (`podSelector: {}`)
- **`policyTypes`:** `["Egress"]`
- **Egress rule:** Allow traffic to namespace `kube-system` (`namespaceSelector` matching `kubernetes.io/metadata.name: kube-system`) on **both `UDP` port `53` and `TCP` port `53`**.

<details>
<summary>Stuck? Open a nudge</summary>

Check `kubectl explain networkpolicy.spec.egress` or fill in Task 3 in `starter/netpol-todo.yaml`.
Inside `spec.egress[0]`, you need:
- `to:` with a `namespaceSelector.matchLabels` entry for `kubernetes.io/metadata.name: kube-system`
- `ports:` listing `{ protocol: UDP, port: 53 }` and `{ protocol: TCP, port: 53 }`

</details>

### Watch What's Happening Under the Hood

Verify that name resolution snapped back to life while HTTP stays locked down:

```bash
kubectl -n ckad-m08 exec tester -- nslookup api-svc.ckad-m08.svc.cluster.local
kubectl -n ckad-m08 exec tester -- wget -T 2 -qO- http://api-svc.ckad-m08.svc.cluster.local/ || echo "HTTP still blocked (expected!)"
```

Calico merged `allow-dns-egress` additively with `default-deny-all`: DNS flows, everything else is still dropped.

---

## Part 4: Zero-Trust Keycards (And the Two Biggest CKAD Traps!)

> [!NOTE]
> **Vocabulary Box — New Terms Here**
> - **`podSelector`** — Selects which Pods a `NetworkPolicy` locks down (or which peer Pods in the *same* namespace are allowed to connect); an empty `{}` selects every Pod in the namespace.
> - **YAML List Dash (`-`) AND vs. OR** — Under `from:` or `to:`, placing `podSelector` and `namespaceSelector` under **one `-`** means logical **AND** (matching Pod *inside* that namespace), while placing them under **two separate `-` dashes** means logical **OR** (either rule matches).
> - **DNAT (Destination Network Address Translation)** — Packet rewriting done by `kube-proxy` *before* traffic reaches a Pod's Calico interface, turning Service port `80` into container port `8080`—which is why Calico rules must specify the **Pod's `containerPort` (`8080`)**, not Service port `80`.

Now we only want to hand out **three exact keycards**—leaving `rogue` locked out in the hallway forever:

```text
  Traefik (ns=traefik) ──[TCP 80]───► frontend (role=frontend)
  Traefik (ns=traefik) ──[TCP 8080]─► api (role=api)
  tester / frontend    ──[TCP 8080]─► api (role=api)      (needs Egress on frontend + Ingress on api!)
  rogue (role=rogue)   ──[BLOCKED]──X api (role=api)
```

Before you write a single line of YAML, burn these **two famous exam traps** into memory:

#### Trap 1: The Infamous Single YAML Dash (`-`) — AND vs. OR!

In `allow-to-api`, we want traffic from `(Pods with role=frontend in ckad-m08)` **OR** `(any Pod in namespace traefik)`. Watch what happens if you forget the second `-`:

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

#### Trap 2: Wait—why does NetworkPolicy use container port `8080` instead of Service port `80`?

Even though `tester` dials `http://api-svc:80`, `kube-proxy` rewrites (DNATs) the packet's destination to `<api-Pod-IP>:8080` **before** it hits the Pod's Calico network interface! If you write `port: 80` in `allow-to-api` or `allow-frontend-egress`, Calico will inspect the packet arriving for port `8080` and silently drop every single one. Always use the **Pod's `containerPort`** (`8080` for `api`, `80` for `frontend`).

### Before You Run It — Predict!

Suppose you apply `allow-to-api` (allowing Ingress from `role=frontend` on TCP `8080`), **pause before** applying `allow-frontend-egress`, and run `tester` → `api-svc`.

**Pause and predict:** Will `tester` succeed yet—yes or no? Why?

*(Remember: `default-deny-all` locked BOTH directions on every Pod! Opening the destination's front door doesn't unlock the caller's exit door!)*

### Mission 4 — Issue the Three Minimal Keycards

Create these three `NetworkPolicy` resources in namespace `ckad-m08`:

1. **`allow-to-api`**
   - Selects Pods with `role: api`
   - `policyTypes: ["Ingress"]`
   - Allows Ingress on **TCP port `8080`** from:
     - Pods with `role: frontend` in `ckad-m08`, **OR**
     - Pods in namespace `traefik` (`kubernetes.io/metadata.name: traefik`)
2. **`allow-frontend-egress`**
   - Selects Pods with `role: frontend`
   - `policyTypes: ["Egress"]`
   - Allows Egress on **TCP port `8080`** ONLY to Pods with `role: api` in `ckad-m08`
3. **`allow-ingress-to-frontend`**
   - Selects Pods with `role: frontend`
   - `policyTypes: ["Ingress"]`
   - Allows Ingress on **TCP port `80`** ONLY from Pods in namespace `traefik` (`kubernetes.io/metadata.name: traefik`)

<details>
<summary>Stuck? Open a nudge</summary>

Skeletons for all three live in `starter/netpol-todo.yaml`.
After applying, run `kubectl -n ckad-m08 describe netpol allow-to-api`! Kubernetes prints the parsed rules in plain English—verify you see **two separate** `From:` entries (one `PodSelector`, one `NamespaceSelector`), NOT a combined single entry!

</details>

### Watch What's Happening Under the Hood

Run the full live zero-trust proof—legitimate traffic flows, and `rogue` hits a brick wall:

```bash
kubectl -n ckad-m08 describe netpol allow-to-api allow-frontend-egress allow-ingress-to-frontend

# 1. Both Traefik Ingress routes must work again:
curl -sf -H "Host: taskpulse.local" http://127.0.0.1:8080/api && echo ""
curl -sf -H "Host: taskpulse.local" http://127.0.0.1:8080/ | grep -i nginx

# 2. tester (role=frontend) MUST reach api-svc:
kubectl -n ckad-m08 exec tester -- wget -T 3 -qO- http://api-svc.ckad-m08.svc.cluster.local/ && echo ""

# 3. rogue (role=rogue) MUST BE BLOCKED by Calico:
kubectl -n ckad-m08 exec rogue -- wget -T 3 -qO- http://api-svc.ckad-m08.svc.cluster.local/ && echo "UNEXPECTED SUCCESS!" || echo "BLOCKED BY CALICO (PASS!)"
```

---

## Verify & Lock It In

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
