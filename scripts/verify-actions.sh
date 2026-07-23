#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"
load_env

wait_for_success() {
  local repo_name=$1
  local i status response
  for ((i = 1; i <= 180; i++)); do
    response=$(gitea_api "$GITEA_URL" GET \
      "/api/v1/repos/$(urlencode "$INT_GITEA_ORG")/$(urlencode "$repo_name")/actions/tasks?limit=1")
    status=$(jq -r '.workflow_runs[0].status // "waiting"' <<<"$response")
    case "$status" in
      success)
        log "Actions passed: $repo_name"
        return 0
        ;;
      failure|cancelled)
        jq '.workflow_runs[0]' <<<"$response" >&2
        die "Actions failed: $repo_name ($status)"
        ;;
    esac
    sleep 2
  done
  die "timed out waiting for Actions: $repo_name"
}

for repo_name in $(repo_names) integration; do
  wait_for_success "$repo_name"
done

log "All component and integration Actions passed"
