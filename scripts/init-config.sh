#!/usr/bin/env bash
set -euo pipefail

POC_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
target="$POC_ROOT/.env"

python3 - "$POC_ROOT/.env.example" "$target" <<'PY'
from pathlib import Path
import secrets
import sys

example_path, target_path = map(Path, sys.argv[1:])
example = example_path.read_text()
secret_tokens = {
    "__GITEA_ADMIN_PASSWORD__",
    "__COMPANY_DEVELOPER_PASSWORD__",
    "__GIT_MAINTAINER_PASSWORD__",
    "__SUPPLIER_DEVELOPER_PASSWORD__",
    "__ACTIONS_BOT_PASSWORD__",
    "__GITEA_RUNNER_REGISTRATION_TOKEN__",
}
for token in secret_tokens:
    example = example.replace(token, secrets.token_urlsafe(24))

if not target_path.exists():
    target_path.write_text(example)
    print(f"Created {target_path} with generated Gitea passwords.")
else:
    current = target_path.read_text()
    existing = {
        line.split("=", 1)[0]
        for line in current.splitlines()
        if line and not line.startswith("#") and "=" in line
    }
    additions = [
        line for line in example.splitlines()
        if line and not line.startswith("#") and "=" in line and line.split("=", 1)[0] not in existing
    ]
    if additions:
        with target_path.open("a") as output:
            output.write("\n# Added by config migration\n" + "\n".join(additions) + "\n")
        print(f"Added {len(additions)} new settings to {target_path}.")
PY
chmod 600 "$target"
echo "Review POC_HOST, ports, and image names before running setup.sh."
