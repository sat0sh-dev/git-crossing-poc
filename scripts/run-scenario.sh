#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"
load_env
require_base_tools

handoff_id=${1:-HANDOFF-$(date '+%Y')-001}
feature_id=${2:-DEMO-001}
sequence=${3:-$(date '+%y%m%d')-01}

[[ -f "$STATE_DIR/setup-complete" ]] || die "run ./scripts/setup.sh first"
[[ -f "$STATE_DIR/gerrit-setup-complete" ]] || die "complete Gerrit bootstrap and run ./scripts/setup-gerrit.sh first"

log "Step 1/4: company developer"
"$POC_ROOT/scripts/company-developer.sh" "$feature_id"

log "Step 2/4: Git maintainer publishes handoff"
"$POC_ROOT/scripts/git-maintainer.sh" prepare-handoff "$handoff_id" "$feature_id" "$sequence"
handoff_branch=$(<"$STATE_DIR/last-handoff-branch")

log "Step 3/4: supplier reviews, submits, and returns"
"$POC_ROOT/scripts/supplier-developer.sh" "$handoff_id" "$handoff_branch" "$sequence"
return_branch=$(<"$STATE_DIR/last-return-branch")

log "Step 4/4: Git maintainer accepts return"
"$POC_ROOT/scripts/git-maintainer.sh" accept-return "$handoff_id" "$return_branch"

"$POC_ROOT/scripts/verify-scenario.sh" "$handoff_id" "$handoff_branch" "$return_branch"
log "Scenario completed successfully"

