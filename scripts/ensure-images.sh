#!/usr/bin/env bash
# Helper used by Module 01+ setup.sh scripts so jumping directly to any module
# still works even if Module 00 images haven't been built/loaded yet.
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"
LAB_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLUSTER_NAME="ckad-lab"

ensure_image() {
  local tag="$1" dockerfile="$2" context="$3" build_arg="${4:-}"
  if ! docker image inspect "$tag" >/dev/null 2>&1; then
    echo "  -> Building missing image $tag (normally built in Module 00)..."
    if [[ -n "$build_arg" ]]; then
      docker build -q -t "$tag" -f "$dockerfile" --build-arg "$build_arg" "$context" >/dev/null
    else
      docker build -q -t "$tag" -f "$dockerfile" "$context" >/dev/null
    fi
  fi
  if kind get clusters 2>/dev/null | grep -qx "$CLUSTER_NAME"; then
    # Load into kind if not already present on worker nodes
    if ! docker exec "${CLUSTER_NAME}-worker" crictl images 2>/dev/null | grep -q "${tag%%:*}.*${tag##*:}"; then
      echo "  -> Loading $tag into kind cluster '$CLUSTER_NAME'..."
      kind load docker-image "$tag" --name "$CLUSTER_NAME" >/dev/null 2>&1
    fi
  fi
}

ensure_image "taskpulse-api:1.0"    "$LAB_ROOT/modules/00-containers-and-docker/solution/Dockerfile.api"    "$LAB_ROOT/app/api"    "APP_VERSION=1.0"
ensure_image "taskpulse-api:2.0"    "$LAB_ROOT/modules/00-containers-and-docker/solution/Dockerfile.api"    "$LAB_ROOT/app/api"    "APP_VERSION=2.0"
ensure_image "taskpulse-worker:1.0" "$LAB_ROOT/modules/00-containers-and-docker/solution/Dockerfile.worker" "$LAB_ROOT/app/worker"
