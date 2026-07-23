#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"
load_env
require_command podman

compose ps
cat <<EOF

Gitea:           $GITEA_URL
Int Org:         $GITEA_URL/$INT_GITEA_ORG
Ext Org:         $GITEA_URL/$EXT_GITEA_ORG
Supplier Gerrit: $GERRIT_URL
Git Observer:    $OBSERVER_URL
Gitea Actions:   $GITEA_URL/$INT_GITEA_ORG/integration/actions
EOF
