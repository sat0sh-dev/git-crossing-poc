#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"
load_env

actions_workspace="$WORK_DIR/actions-setup"
encoded_org=$(urlencode "$INT_GITEA_ORG")

ensure_int_repo() {
  local repo_name=$1
  local encoded_repo
  encoded_repo=$(urlencode "$repo_name")
  if gitea_api "$GITEA_URL" GET "/api/v1/repos/$encoded_org/$encoded_repo" >/dev/null 2>&1; then
    return 0
  fi
  gitea_api "$GITEA_URL" POST "/api/v1/orgs/$encoded_org/repos" \
    "$(jq -nc --arg name "$repo_name" \
      '{name:$name,private:true,default_branch:"main",auto_init:false,
        description:"Int multi-repository C++ integration build"}')" >/dev/null
  log "Created private repository: $INT_GITEA_ORG/$repo_name"
}

ensure_actions_team() {
  local team_id payload
  team_id=$(gitea_api "$GITEA_URL" GET "/api/v1/orgs/$encoded_org/teams" \
    | jq -r '.[] | select(.name == "actions-readers") | .id' | head -n1)
  if [[ -z "$team_id" ]]; then
    payload=$(jq -nc \
      '{name:"actions-readers",permission:"read",includes_all_repositories:true,
        can_create_org_repo:false,units:["repo.code","repo.actions"]}')
    team_id=$(gitea_api "$GITEA_URL" POST "/api/v1/orgs/$encoded_org/teams" "$payload" | jq -r '.id')
    log "Created team: $INT_GITEA_ORG/actions-readers"
  fi
  gitea_api "$GITEA_URL" PUT \
    "/api/v1/teams/$team_id/members/$(urlencode "$ACTIONS_BOT_USER")" >/dev/null
}

enable_actions() {
  local repo_name=$1
  gitea_api "$GITEA_URL" PATCH \
    "/api/v1/repos/$encoded_org/$(urlencode "$repo_name")" '{"has_actions":true}' >/dev/null
}

set_org_secret() {
  gitea_api "$GITEA_URL" PUT \
    "/api/v1/orgs/$encoded_org/actions/secrets/POC_GITEA_PASSWORD" \
    "$(jq -nc --arg data "$ACTIONS_BOT_PASSWORD" \
      '{data:$data,description:"Read-only Int repository access for PoC Actions"}')" >/dev/null
}

set_org_variable() {
  local name=$1 value=$2 path
  path="/api/v1/orgs/$encoded_org/actions/variables/$(urlencode "$name")"
  if gitea_api "$GITEA_URL" GET "$path" >/dev/null 2>&1; then
    gitea_api "$GITEA_URL" PUT "$path" "$(jq -nc --arg value "$value" '{value:$value}')" >/dev/null
  else
    gitea_api "$GITEA_URL" POST "$path" "$(jq -nc --arg value "$value" '{value:$value}')" >/dev/null
  fi
}

render_runner_config() {
  local network="${POC_NAME:-git-crossing-poc}_default"
  python3 - "$POC_ROOT/runner/config.yaml.template" "$STATE_DIR/runner-config.yaml" \
    "$network" "$ACTIONS_RUNNER_LABEL" <<'PY'
from pathlib import Path
import sys

source, target = map(Path, sys.argv[1:3])
rendered = source.read_text()
rendered = rendered.replace("__RUNNER_NETWORK__", sys.argv[3])
rendered = rendered.replace("__RUNNER_LABEL__", sys.argv[4])
target.write_text(rendered)
PY
}

start_runner() {
  render_runner_config
  if [[ "${OFFLINE_MODE:-false}" == true ]]; then
    compose --profile actions up -d --no-build gitea-runner
  else
    compose --profile actions up -d --build gitea-runner
  fi
  local i active
  for ((i = 1; i <= 60; i++)); do
    active=$(gitea_api "$GITEA_URL" GET /api/v1/admin/actions/runners 2>/dev/null \
      | jq -r --arg name "$ACTIONS_RUNNER_NAME" \
        '[.runners[]? | select(.name == $name and .status == "online")] | length' || true)
    if [[ "$active" == 1 ]]; then
      log "Gitea Actions runner is online: $ACTIONS_RUNNER_NAME"
      return 0
    fi
    sleep 2
  done
  compose --profile actions logs --no-color --tail=80 gitea-runner >&2 || true
  die "Gitea Actions runner did not become online"
}

sync_repository() {
  local repo_name=$1 source_dir=$2
  local repo_dir="$actions_workspace/$repo_name"
  local remote
  remote=$(int_git_url admin "$repo_name")
  rm -rf "$repo_dir"
  if git ls-remote --exit-code "$remote" refs/heads/main >/dev/null 2>&1; then
    git clone --quiet --branch main "$remote" "$repo_dir"
  else
    mkdir -p "$repo_dir"
    git -C "$repo_dir" init --initial-branch=main >/dev/null
    git -C "$repo_dir" remote add origin "$remote"
  fi
  cp -R "$source_dir/." "$repo_dir/"
  git -C "$repo_dir" config user.name "$GIT_MAINTAINER_NAME"
  git -C "$repo_dir" config user.email "$GIT_MAINTAINER_EMAIL"
  git -C "$repo_dir" add .
  if git -C "$repo_dir" diff --cached --quiet; then
    log "Actions source already current: $INT_GITEA_ORG/$repo_name"
    return 1
  fi
  git -C "$repo_dir" commit -m "Add C++ build and Gitea Actions workflow" >/dev/null
  git -C "$repo_dir" push --quiet origin main
  log "Published Actions source: $INT_GITEA_ORG/$repo_name"
  return 0
}

dispatch_workflow() {
  local repo_name=$1 workflow=$2
  local path="/api/v1/repos/$encoded_org/$(urlencode "$repo_name")/actions/workflows/$(urlencode "$workflow")/dispatches"
  gitea_api "$GITEA_URL" POST "$path" '{"ref":"main"}' >/dev/null
  log "Dispatched workflow: $repo_name/$workflow"
}

ensure_int_repo integration
ensure_actions_team
set_org_secret
set_org_variable POC_GITEA_USER "$ACTIONS_BOT_USER"
set_org_variable POC_GITEA_ORG "$INT_GITEA_ORG"
set_org_variable POC_GITEA_PUBLIC_URL "$GITEA_URL"

while read -r repo_name; do
  enable_actions "$repo_name"
done < <(repo_names)
enable_actions integration

start_runner
mkdir -p "$actions_workspace"

while read -r repo_name; do
  component_source="$actions_workspace/source-$repo_name"
  rm -rf "$component_source"
  mkdir -p "$component_source"
  cp -R "$POC_ROOT/fixtures/$repo_name/." "$component_source/"
  cp -R "$POC_ROOT/templates/component-ci/." "$component_source/"
  if ! sync_repository "$repo_name" "$component_source"; then
    dispatch_workflow "$repo_name" build-test.yaml
  fi
done < <(repo_names)

if ! sync_repository integration "$POC_ROOT/integration-repo"; then
  dispatch_workflow integration integration.yaml
fi

date -Iseconds >"$STATE_DIR/actions-setup-complete"
log "Gitea Actions setup completed"
