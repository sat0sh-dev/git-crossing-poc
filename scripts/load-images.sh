#!/usr/bin/env bash
set -euo pipefail

POC_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
bundle=${1:-"$POC_ROOT/dist/git-crossing-images.tar"}

[[ -f "$bundle" ]] || { echo "ERROR: image bundle not found: $bundle" >&2; exit 1; }
command -v podman >/dev/null 2>&1 || { echo "ERROR: podman not found" >&2; exit 1; }

if [[ -f "$bundle.sha256" ]]; then
  (cd "$(dirname "$bundle")" && sha256sum --check "$(basename "$bundle.sha256")")
fi
podman load --input "$bundle"

cat <<'EOF'
Images loaded. Set OFFLINE_MODE=true in .env, then run:
  ./scripts/setup.sh
EOF
