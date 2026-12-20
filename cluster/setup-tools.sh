#!/usr/bin/env bash
# Idempotently installs kubectl, kind, helm, and kustomize into ~/.local/bin (no root needed).
set -euo pipefail

BIN_DIR="${BIN_DIR:-$HOME/.local/bin}"
mkdir -p "$BIN_DIR"
export PATH="$BIN_DIR:$PATH"

ARCH="$(uname -m)"
case "$ARCH" in
  x86_64)  KARCH="amd64" ;;
  aarch64|arm64) KARCH="arm64" ;;
  *) echo "Unsupported architecture: $ARCH" >&2; exit 1 ;;
esac

OS="$(uname -s | tr '[:upper:]' '[:lower:]')"

echo "==> Installing Kubernetes CLI tools into $BIN_DIR ($OS/$KARCH)"

# 1. kubectl
if ! command -v kubectl >/dev/null 2>&1; then
  KUBECTL_VER="$(curl -fsSL https://dl.k8s.io/release/stable.txt)"
  echo "  -> Installing kubectl ${KUBECTL_VER}..."
  curl -fsSL "https://dl.k8s.io/release/${KUBECTL_VER}/bin/${OS}/${KARCH}/kubectl" -o "$BIN_DIR/kubectl"
  chmod +x "$BIN_DIR/kubectl"
else
  echo "  -> kubectl already installed: $(kubectl version --client --short 2>/dev/null || kubectl version --client | head -n1)"
fi

# 2. kind
if ! command -v kind >/dev/null 2>&1; then
  KIND_VER="${KIND_VER:-v0.27.0}"
  echo "  -> Installing kind ${KIND_VER}..."
  curl -fsSL "https://kind.sigs.k8s.io/dl/${KIND_VER}/kind-${OS}-${KARCH}" -o "$BIN_DIR/kind"
  chmod +x "$BIN_DIR/kind"
else
  echo "  -> kind already installed: $(kind version)"
fi

# 3. helm
if ! command -v helm >/dev/null 2>&1; then
  HELM_VER="${HELM_VER:-v3.17.2}"
  echo "  -> Installing helm ${HELM_VER}..."
  TMP_DIR="$(mktemp -d)"
  curl -fsSL "https://get.helm.sh/helm-${HELM_VER}-${OS}-${KARCH}.tar.gz" -o "$TMP_DIR/helm.tgz"
  tar -xzf "$TMP_DIR/helm.tgz" -C "$TMP_DIR"
  mv "$TMP_DIR/${OS}-${KARCH}/helm" "$BIN_DIR/helm"
  chmod +x "$BIN_DIR/helm"
  rm -rf "$TMP_DIR"
else
  echo "  -> helm already installed: $(helm version --short)"
fi

# 4. kustomize
if ! command -v kustomize >/dev/null 2>&1; then
  KUST_VER="${KUST_VER:-v5.6.0}"
  echo "  -> Installing kustomize ${KUST_VER}..."
  TMP_DIR="$(mktemp -d)"
  curl -fsSL "https://github.com/kubernetes-sigs/kustomize/releases/download/kustomize%2F${KUST_VER}/kustomize_${KUST_VER}_${OS}_${KARCH}.tar.gz" -o "$TMP_DIR/kust.tgz"
  tar -xzf "$TMP_DIR/kust.tgz" -C "$TMP_DIR"
  mv "$TMP_DIR/kustomize" "$BIN_DIR/kustomize"
  chmod +x "$BIN_DIR/kustomize"
  rm -rf "$TMP_DIR"
else
  echo "  -> kustomize already installed: $(kustomize version)"
fi

# Ensure ~/.local/bin is in ~/.bashrc
if [[ -f "$HOME/.bashrc" ]] && ! grep -q 'export PATH="$HOME/.local/bin:$PATH"' "$HOME/.bashrc"; then
  echo '' >> "$HOME/.bashrc"
  echo '# CKAD lab CLI tools' >> "$HOME/.bashrc"
  echo 'export PATH="$HOME/.local/bin:$PATH"' >> "$HOME/.bashrc"
fi

echo "==> Done! Versions:"
echo "  kubectl:   $(kubectl version --client 2>/dev/null | head -n1)"
echo "  kind:      $(kind version)"
echo "  helm:      $(helm version --short)"
echo "  kustomize: $(kustomize version)"
