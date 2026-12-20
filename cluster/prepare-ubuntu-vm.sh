#!/usr/bin/env bash
# Prepares a fresh Ubuntu Desktop/Server VM (e.g., Ubuntu 26.04 in VMware Workstation Player)
# for the CKAD hands-on lab: installs Docker, VMware guest tools, essentials, tunes inotify
# limits for 3-node kind clusters, configures vim/bash aliases, and installs kubectl/kind/helm/kustomize.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "==> [1/5] Installing base packages, VMware guest tools, and Docker..."
sudo apt-get update
sudo apt-get install -y \
  ca-certificates \
  curl \
  git \
  jq \
  vim \
  bash-completion \
  apt-transport-https \
  open-vm-tools \
  open-vm-tools-desktop \
  docker.io

sudo systemctl enable --now docker

echo "==> [2/5] Granting '$USER' permission to run Docker without sudo..."
sudo usermod -aG docker "$USER"

echo "==> [3/5] Tuning kernel inotify limits for multi-node kind + Calico..."
sudo tee /etc/sysctl.d/99-kind-ckad.conf >/dev/null <<'EOF'
# Prevents 'too many open files' in 3-node kind clusters with Calico & Traefik
fs.inotify.max_user_watches = 524288
fs.inotify.max_user_instances = 512
EOF
sudo sysctl --system >/dev/null

echo "==> [4/5] Configuring CKAD-friendly vim YAML indentation & bash aliases..."
if [[ ! -f "$HOME/.vimrc" ]] || ! grep -q "expandtab" "$HOME/.vimrc"; then
  cat >> "$HOME/.vimrc" <<'EOF'
set tabstop=2
set shiftwidth=2
set expandtab
set autoindent
set number
EOF
fi

if [[ -f "$HOME/.bashrc" ]] && ! grep -q "alias k=kubectl" "$HOME/.bashrc"; then
  cat >> "$HOME/.bashrc" <<'EOF'

# CKAD exam-speed shell helpers
export PATH="$HOME/.local/bin:$PATH"
if command -v kubectl >/dev/null 2>&1; then
  source <(kubectl completion bash)
  alias k=kubectl
  complete -o default -F __start_kubectl k
fi
export do="--dry-run=client -o yaml"
export now="--force --grace-period=0"
alias kn='kubectl config set-context --current --namespace'
EOF
fi

echo "==> [5/5] Installing kubectl, kind, helm, and kustomize..."
"$SCRIPT_DIR/setup-tools.sh"

echo ""
echo "=================================================================="
echo "  Ubuntu VM prep complete!"
echo "  IMPORTANT: Log out and log back in (or run: newgrp docker)"
echo "  so your 'docker' group membership takes effect, then run:"
echo "    ./cluster/bootstrap-cluster.sh"
echo "    ./cluster/check-cluster.sh"
echo "=================================================================="
