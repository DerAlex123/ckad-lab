#!/usr/bin/env bash
# Prepare a clean starting state for Module 00 (Containers & Docker).
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"
MOD_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAB_ROOT="$(cd "$MOD_DIR/../.." && pwd)"

echo "=== Preparing Module 00: Containers & Docker ==="

if ! command -v docker >/dev/null 2>&1; then
  echo "ERROR: docker CLI not found on PATH." >&2
  exit 1
fi

# Clean up any previous Module 00 outputs so the learner starts fresh
docker rm -f taskpulse-api-test >/dev/null 2>&1 || true
rm -f /tmp/taskpulse-api-1.0.tar

for img in taskpulse-api:1.0 taskpulse-api:2.0 taskpulse-worker:1.0; do
  docker rmi -f "$img" >/dev/null 2>&1 || true
done

echo "  -> Cleared previous taskpulse-* local image tags and /tmp/taskpulse-api-1.0.tar."
echo "  -> Starter templates are in: $MOD_DIR/starter/"
echo "  -> Application source code is in:"
echo "       $LAB_ROOT/app/api/server.py"
echo "       $LAB_ROOT/app/worker/worker.py"
echo ""
echo "Ready! Open README.md and complete Missions 1-4, then run ./verify.sh"
