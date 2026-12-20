#!/usr/bin/env bash
# Reference solution script for Module 00: Containers & Docker
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"
SOL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAB_ROOT="$(cd "$SOL_DIR/../../.." && pwd)"
CLUSTER_NAME="ckad-lab"

echo "=== Applying Module 00 Reference Solution ==="

# 1. Build taskpulse-api:1.0 and 2.0
docker build -t taskpulse-api:1.0 \
  -f "$SOL_DIR/Dockerfile.api" \
  --build-arg APP_VERSION=1.0 \
  "$LAB_ROOT/app/api"

docker build -t taskpulse-api:2.0 \
  -f "$SOL_DIR/Dockerfile.api" \
  --build-arg APP_VERSION=2.0 \
  "$LAB_ROOT/app/api"

# 2. Build taskpulse-worker:1.0
docker build -t taskpulse-worker:1.0 \
  -f "$SOL_DIR/Dockerfile.worker" \
  "$LAB_ROOT/app/worker"

# 3. Export taskpulse-api:1.0 to OCI/Docker tar archive
docker save -o /tmp/taskpulse-api-1.0.tar taskpulse-api:1.0

# 4. Load images into kind cluster if running
if command -v kind >/dev/null 2>&1 && kind get clusters 2>/dev/null | grep -qx "$CLUSTER_NAME"; then
  kind load docker-image taskpulse-api:1.0 taskpulse-api:2.0 taskpulse-worker:1.0 --name "$CLUSTER_NAME"
fi

echo "=== Module 00 Solution Applied ==="
