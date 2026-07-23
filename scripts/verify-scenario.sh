#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"
load_env
require_base_tools

handoff_id=${1:-}
handoff_branch=${2:-}
return_branch=${3:-}
[[ -n "$handoff_id" && -n "$handoff_branch" && -n "$return_branch" ]] \
  || die "usage: verify-scenario.sh HANDOFF-ID HANDOFF-BRANCH RETURN-BRANCH"

workspace="$WORK_DIR/verify/$handoff_id"
rm -rf "$workspace"
mkdir -p "$workspace"

control_dir="$workspace/control"
git clone --quiet --branch "$return_branch" "$(ext_git_url maintainer handoff-control)" "$control_dir"
manifest="$control_dir/return/$handoff_id.yaml"
"$POC_ROOT/scripts/validate-manifest.py" --return "$manifest"

count=$(jq '.repositories | length' "$manifest")
for ((i = 0; i < count; i++)); do
  repo_name=$(jq -r ".repositories[$i].name" "$manifest")
  path=$(jq -r ".repositories[$i].path" "$manifest")
  handoff_commit=$(jq -r ".repositories[$i].handoff_commit" "$manifest")
  submitted_commit=$(jq -r ".repositories[$i].submitted_commit" "$manifest")
  [[ "$handoff_commit" != "$submitted_commit" ]] || die "hash did not change: $path"
  int_mirror=$(git ls-remote "$(int_git_url maintainer "$repo_name")" "refs/heads/${SUPPLIER_CODE}/mirror" | cut -f1)
  ext_return=$(git ls-remote "$(ext_git_url maintainer "$repo_name")" "refs/heads/$return_branch" | cut -f1)
  gerrit_main=$(git ls-remote "$(gerrit_git_url "$path")" refs/heads/main | cut -f1)
  [[ "$submitted_commit" == "$int_mirror" ]] || die "Int mirror mismatch: $path"
  [[ "$submitted_commit" == "$ext_return" ]] || die "Ext return mismatch: $path"
  [[ "$submitted_commit" == "$gerrit_main" ]] || die "Gerrit main mismatch: $path"
  log "Verified $path: handoff ${handoff_commit:0:8} -> submitted ${submitted_commit:0:8}"
done

log "All repositories passed end-to-end verification"
