#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"
load_env
require_base_tools

feature_id=${1:-DEMO-001}
branch="nml/feature/$feature_id"
workspace="$WORK_DIR/company-developer/$feature_id"
manifest_url=$(int_git_url company manifests)

rm -rf "$workspace"
mkdir -p "$workspace"
log "Initializing repo workspace for $feature_id"
(
  cd "$workspace"
  # The manifest contains credential-free URLs. Inject the company account only
  # for Git subprocesses spawned by repo, without persisting the password.
  export GIT_CONFIG_COUNT=1
  export GIT_CONFIG_KEY_0="url.$(gitea_org_url company "$INT_GITEA_ORG").insteadOf"
  export GIT_CONFIG_VALUE_0="$GITEA_URL/$INT_GITEA_ORG/"
  repo init -q -u "$manifest_url" -b main -m default.xml
  repo sync -q -c
)

commit_change() {
  local path=$1
  local repo_name=$2
  local content=$3
  local file=$4
  local change_id
  change_id=$(change_id_for "$feature_id:$repo_name")
  git -C "$workspace/$path" checkout -B "$branch" "int/${SUPPLIER_CODE}/mirror"
  printf '%s\n' "$content" >>"$workspace/$path/$file"
  git -C "$workspace/$path" config user.name "$COMPANY_DEVELOPER_NAME"
  git -C "$workspace/$path" config user.email "$COMPANY_DEVELOPER_EMAIL"
  git -C "$workspace/$path" add "$file"
  git -C "$workspace/$path" commit -m "Implement $feature_id in $path" -m "Change-Id: $change_id" >/dev/null
  local new_commit
  new_commit=$(git -C "$workspace/$path" rev-parse HEAD)
  git -C "$workspace/$path" push "$(int_git_url company "$repo_name")" "HEAD:refs/heads/$branch" >/dev/null
  record_event "$COMPANY_DEVELOPER_NAME" feature-push int "$path" "$branch" "" "$new_commit" "$change_id" ""
  log "Pushed $branch: $path ($change_id)"
}

commit_change platform/frameworks/base platform-frameworks-base \
  "feature.demo.api=$feature_id" config/base.properties
commit_change packages/apps/Settings packages-apps-Settings \
  "demo.menu.feature=$feature_id" config/settings.properties
commit_change vendor/nml/demo vendor-nml-demo \
  "demo.feature=$feature_id" config/product.properties

log "Company developer flow completed: $branch"
