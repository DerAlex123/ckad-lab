# Module 08 — Reference Solution Walkthrough

## Task 1 — Traefik L7 Ingress (`taskpulse-ingress`)

Applied from `solution/taskpulse-ingress.yaml`:
- `ingressClassName: traefik` binds the Ingress to the Traefik controller running in namespace `traefik`.
- Host `taskpulse.local` routes `/api` (`Prefix`) → `api-svc:80` and `/` (`Prefix`) → `frontend-svc:80`.

Fast exam generator (note `*` sets `pathType: Prefix` in `kubectl create ingress`):
```bash
kubectl -n ckad-m08 create ingress taskpulse-ingress \
  --class=traefik \
  --rule="taskpulse.local/api*=api-svc:80" \
  --rule="taskpulse.local/*=frontend-svc:80" \
  --dry-run=client -o yaml > taskpulse-ingress.yaml
# Verify path is "/api" and "/" with pathType: Prefix, then apply
```

---

## Task 2 — Default-Deny Baseline (`default-deny-all`)

Applied from `solution/netpol-default-deny.yaml`:
- `podSelector: {}` selects every Pod in `ckad-m08`.
- `policyTypes: ["Ingress", "Egress"]` with no `ingress:` or `egress:` rules drops all inbound and outbound traffic by default.

---

## Task 3 — CoreDNS Egress (`allow-dns-egress`)

Applied from `solution/netpol-allow-dns.yaml`:
- Allows all Pods in `ckad-m08` (`podSelector: {}`) to send UDP `53` and TCP `53` to namespace `kube-system` via the automatic namespace label `kubernetes.io/metadata.name: kube-system`.

---

## Task 4 — Zero-Trust Tier NetworkPolicies

1. **`allow-to-api`** (`solution/netpol-allow-to-api.yaml`):
   - Selects `role: api`.
   - Uses **two separate `- ` entries** under `ingress[0].from` so `role: frontend` **OR** namespace `traefik` are allowed on Pod containerPort TCP `8080`.
2. **`allow-frontend-egress`** (`solution/netpol-allow-frontend-egress.yaml`):
   - Selects `role: frontend` (which covers both `frontend` Deployment Pods and the `tester` Pod!).
   - Permits Egress on TCP `8080` exclusively to Pods with `role: api`.
3. **`allow-ingress-to-frontend`** (`solution/netpol-allow-ingress-to-frontend.yaml`):
   - Selects `role: frontend`.
   - Permits Ingress on TCP `80` exclusively from namespace `traefik`.

---

## Quick Apply & Verify

```bash
./solution/apply.sh
./verify.sh
```
