# Module 09 — Reference Solution Walkthrough

## Task 1 — Helm Install (`ckad-m09-helm`)

Using a declarative values file (`solution/helm-values-v1.yaml`) avoids `--set` float-coercion mistakes (`"1.0"` becoming `1`):

```bash
helm install taskpulse ./starter/taskpulse-chart \
  -n ckad-m09-helm \
  -f solution/helm-values-v1.yaml \
  --wait
```

Equivalent imperative flags (note `--set-string` for `image.tag`):
```bash
helm install taskpulse ./starter/taskpulse-chart \
  -n ckad-m09-helm \
  --set replicaCount=2 \
  --set-string image.tag=1.0 \
  --set config.appEnv=helm-staging \
  --wait
```

---

## Task 2 — Helm Upgrade & Rollback Practice (`ckad-m09-helm`)

Upgrade to v2 (`solution/helm-values-v2.yaml` preserves `config.appEnv: "helm-staging"` while bumping `image.tag: "2.0"` and `replicaCount: 3`):

```bash
helm upgrade taskpulse ./starter/taskpulse-chart \
  -n ckad-m09-helm \
  -f solution/helm-values-v2.yaml \
  --wait
```

Optional revision-history and rollback drill:
```bash
helm history taskpulse -n ckad-m09-helm
helm rollback taskpulse 1 -n ckad-m09-helm --wait   # creates revision 3 (back to 1.0)
helm rollback taskpulse 2 -n ckad-m09-helm --wait   # creates revision 4 (back to 2.0)
```

---

## Task 3 — Kustomize Overlays (`ckad-m09-dev` & `ckad-m09-prod`)

See `solution/kustomize/overlays/dev/kustomization.yaml` and `solution/kustomize/overlays/prod/kustomization.yaml`.

Key patterns demonstrated:
- **`namespace` & `namePrefix`**: Automatically renames resources (`dev-taskpulse-api`, `prod-taskpulse-api`) and updates internal cross-references.
- **`replicas`**: Targets the **base** Deployment name (`taskpulse-api`), even though `namePrefix` renames it!
- **`images`**: Rewrites `taskpulse-api:1.0` → `taskpulse-api:2.0` cleanly without writing a patch.
- **`configMapGenerator` with `behavior: merge`**: Overrides `APP_ENV` from `base` → `dev` / `prod`, appends a content hash suffix to the generated ConfigMap, and updates the Deployment's `envFrom.configMapRef.name` automatically.

Preview and apply:
```bash
kubectl kustomize solution/kustomize/overlays/dev
kubectl kustomize solution/kustomize/overlays/prod

kubectl apply -k solution/kustomize/overlays/dev
kubectl apply -k solution/kustomize/overlays/prod
```

---

## Quick Apply & Verify

```bash
./solution/apply.sh
./verify.sh
```
