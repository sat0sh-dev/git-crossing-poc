#!/usr/bin/env bash
set -euo pipefail

POC_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
target="$POC_ROOT/.env"

if [[ -f "$target" ]]; then
  echo ".env already exists: $target"
  exit 0
fi

python3 - "$POC_ROOT/.env.example" "$target" <<'PY'
from pathlib import Path
import secrets
import sys

source = Path(sys.argv[1]).read_text()
password = secrets.token_urlsafe(24)
Path(sys.argv[2]).write_text(source.replace("__GENERATE_ON_INIT__", password))
PY
chmod 600 "$target"
echo "Created $target with a generated Gitea administrator password."
echo "Review POC_HOST, ports, and image names before running setup.sh."
