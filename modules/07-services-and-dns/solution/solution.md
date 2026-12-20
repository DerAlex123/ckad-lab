# Module 07 — Reference Solution Walkthrough

## Task 1 — ClusterIP Service (`taskpulse-api-svc`)

Fast exam command using imperative dry-run (or apply `solution/taskpulse-api-svc.yaml`):

```bash
kubectl -n ckad-m07 expose deployment taskpulse-api \
  --name=taskpulse-api-svc \
  --port=80 --target-port=8080
```

`kubectl expose deployment` automatically copies the Deployment's `spec.selector.matchLabels` (`app=taskpulse,tier=api`) and creates a `ClusterIP` Service.

---

## Task 2 — NodePort Service (`taskpulse-nodeport`)

Because `kubectl expose` doesn't accept a `--node-port` flag directly, generate YAML and add `nodePort: 30090` (see `solution/taskpulse-nodeport.yaml`):

```bash
kubectl -n ckad-m07 expose deployment taskpulse-api \
  --name=taskpulse-nodeport \
  --type=NodePort \
  --port=80 --target-port=8080 \
  --dry-run=client -o yaml > taskpulse-nodeport.yaml
# Edit taskpulse-nodeport.yaml to add `nodePort: 30090` under spec.ports[0]
kubectl apply -f taskpulse-nodeport.yaml
```

---

## Task 3 — Headless Service (`taskpulse-headless`)

Setting `spec.clusterIP: None` disables VIP allocation and tells CoreDNS to return direct Pod `A` records (see `solution/taskpulse-headless.yaml`):

```bash
kubectl apply -f solution/taskpulse-headless.yaml
```

---

## Task 4 — Fixing `broken-selector-svc` and `broken-port-svc`

1. **`broken-selector-svc`** had `selector.app: taskpulse-wrong`, resulting in zero ready addresses in its `EndpointSlice`. Replacing the selector with `app: taskpulse` and `tier: api` populates both Ready Pod IPs immediately.
2. **`broken-port-svc`** had the right selector (so its `EndpointSlice` showed 2 Ready IPs!) but `targetPort: 9090` instead of `8080`, causing `Connection refused`. Updating `targetPort: 8080` restores HTTP traffic immediately.

```bash
kubectl apply -f solution/fixed-broken-services.yaml
```

---

## Task 5 — Cross-Namespace CoreDNS Verification

```bash
{
  kubectl -n ckad-m07-client exec dns-client -- nslookup taskpulse-api-svc.ckad-m07.svc.cluster.local
  kubectl -n ckad-m07-client exec dns-client -- wget -qO- http://taskpulse-api-svc.ckad-m07.svc.cluster.local/
  echo ""
} > /tmp/m07-dns.txt
```

---

## Quick Apply & Verify

```bash
./solution/apply.sh
./verify.sh
```
