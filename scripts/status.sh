#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"
load_env
require_command podman

compose ps
cat <<EOF

Int Gitea:       $INT_URL
Ext Gitea:       $EXT_URL
Supplier Gerrit: $GERRIT_URL
Git Observer:    $OBSERVER_URL
EOF
