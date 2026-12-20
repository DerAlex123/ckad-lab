#!/usr/bin/env bash
# Verification script for Module 00: Containers & Docker
set -uo pipefail

export PATH="$HOME/.local/bin:$PATH"
LAB_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$LAB_ROOT/scripts/lab-lib.sh"

CLUSTER_NAME="ckad-lab"
TAR_PATH="/tmp/taskpulse-api-1.0.tar"

lab_header "Verifying Module 00: Containers & Docker"

# 1. Check all 3 images exist locally in Docker
for img in taskpulse-api:1.0 taskpulse-api:2.0 taskpulse-worker:1.0; do
  assert_cmd "Docker image '$img' exists" \
    "docker image inspect '$img'" \
    "Build '$img' with 'docker build -t $img -f <Dockerfile> <context>'."
done

# 2. Verify numeric UID 1000 (Config.User) on all 3 images
check_uid_1000() {
  local img="$1"
  local user=""
  user="$(docker image inspect "$img" --format '{{.Config.User}}' 2>/dev/null || true)"
  if [[ "$user" == "1000" || "$user" == "1000:1000" ]]; then
    pass "Image '$img' runs as numeric non-root UID 1000 (Config.User='$user')"
  else
    fail "Image '$img' runs as numeric non-root UID 1000 (got Config.User='$user')" \
      "Set 'USER 1000' in your Dockerfile (Kubernetes runAsNonRoot requires a numeric UID, not a username)."
  fi
}

check_uid_1000 "taskpulse-api:1.0"
check_uid_1000 "taskpulse-api:2.0"
check_uid_1000 "taskpulse-worker:1.0"

# 3. Verify APP_VERSION env in taskpulse-api:1.0 and 2.0
env_1="$(docker image inspect taskpulse-api:1.0 --format '{{range .Config.Env}}{{println .}}{{end}}' 2>/dev/null || true)"
env_2="$(docker image inspect taskpulse-api:2.0 --format '{{range .Config.Env}}{{println .}}{{end}}' 2>/dev/null || true)"

assert_contains "Image 'taskpulse-api:1.0' sets ENV APP_VERSION=1.0" "$env_1" "APP_VERSION=1.0" \
  "Declare 'ARG APP_VERSION=1.0' and 'ENV APP_VERSION=\${APP_VERSION}' in Dockerfile.api."
assert_contains "Image 'taskpulse-api:2.0' sets ENV APP_VERSION=2.0" "$env_2" "APP_VERSION=2.0" \
  "Rebuild 2.0 with '--build-arg APP_VERSION=2.0' and ensure 'ENV APP_VERSION=\${APP_VERSION}' is in Dockerfile.api."

# 4. Verify tar archive export
if [[ -s "$TAR_PATH" ]]; then
  pass "Archive '$TAR_PATH' exists and is non-empty"
  tar_entries="$(tar -tf "$TAR_PATH" 2>/dev/null || true)"
  if echo "$tar_entries" | grep -qE '(manifest\.json|oci-layout)'; then
    pass "Archive '$TAR_PATH' is a valid Docker/OCI image archive"
  else
    fail "Archive '$TAR_PATH' does not look like a Docker/OCI image archive" \
      "Export using 'docker save -o $TAR_PATH taskpulse-api:1.0' (not 'docker export')."
  fi
else
  fail "Archive '$TAR_PATH' exists and is non-empty" \
    "Run 'docker save -o $TAR_PATH taskpulse-api:1.0'."
fi

# 5. Verify images are loaded into kind cluster (if cluster exists)
if command -v kind >/dev/null 2>&1 && kind get clusters 2>/dev/null | grep -qx "$CLUSTER_NAME"; then
  worker_images="$(docker exec "${CLUSTER_NAME}-worker" crictl images 2>/dev/null || true)"
  for img in taskpulse-api:1.0 taskpulse-api:2.0 taskpulse-worker:1.0; do
    repo="${img%%:*}"
    tag="${img##*:}"
    if echo "$worker_images" | grep -qE "${repo}[[:space:]]+${tag}[[:space:]]"; then
      pass "Image '$img' is loaded in kind node '${CLUSTER_NAME}-worker'"
    else
      fail "Image '$img' is loaded in kind node '${CLUSTER_NAME}-worker'" \
        "Run 'kind load docker-image $img --name $CLUSTER_NAME'."
    fi
  done
else
  echo "  [INFO] kind cluster '$CLUSTER_NAME' not running; skipping kind node image checks."
fi

lab_summary
