#!/usr/bin/env bash
# Cleanly deletes the ckad-lab kind cluster.
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH"

CLUSTER_NAME="ckad-lab"
echo "==> Deleting kind cluster '$CLUSTER_NAME'..."
kind delete cluster --name "$CLUSTER_NAME"
echo "==> Cluster deleted."
