#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"
load_env
require_base_tools
[[ -n "${GERRIT_ADMIN_USER:-}" ]] || die "GERRIT_ADMIN_USER is not set in .env"
[[ -n "${GERRIT_ADMIN_TOKEN:-}" ]] || die "GERRIT_ADMIN_TOKEN is not set in .env"
wait_http "Supplier Gerrit" "$GERRIT_URL/config/server/version"

administrators_uuid() {
  gerrit_api GET /groups/ | strip_gerrit_xssi | jq -r '.Administrators.id'
}

bootstrap_access_payload() {
  local operation=$1
  local group_id=$2
  jq -nc --arg operation "$operation" --arg id "$group_id" \
    '{($operation):{"refs/heads/*":{permissions:{
      push:{rules:{($id):{action:"ALLOW",force:true}}},
      create:{rules:{($id):{action:"ALLOW"}}},
      forgeAuthor:{rules:{($id):{action:"ALLOW"}}},
      forgeCommitter:{rules:{($id):{action:"ALLOW"}}}
    }}}}'
}

set_bootstrap_access() {
  local project=$1
  local operation=$2
  local encoded group_id payload
  encoded=$(urlencode "$project")
  group_id=$(administrators_uuid)
  [[ -n "$group_id" && "$group_id" != null ]] || die "Administrators group UUID not found"
  payload=$(bootstrap_access_payload "$operation" "$group_id")
  gerrit_api POST "/projects/$encoded/access" "$payload" >/dev/null
}

ensure_project() {
  local project=$1
  local encoded
  encoded=$(urlencode "$project")
  if gerrit_api GET "/projects/$encoded" >/dev/null 2>&1; then
    return 0
  fi
  gerrit_api PUT "/projects/$encoded" '{"create_empty_commit":false,"submit_type":"MERGE_IF_NECESSARY"}' >/dev/null
  log "Created Gerrit project: $project"
}

seed_gerrit_project() {
  local project=$1
  local repo_name=$2
  local dir="$WORK_DIR/gerrit-setup/$repo_name"
  local int_remote target
  int_remote=$(git_url "$INT_URL" "$repo_name")
  target=$(gerrit_git_url "$project")
  if git ls-remote --exit-code "$target" refs/heads/main >/dev/null 2>&1; then
    return 0
  fi
  rm -rf "$dir"
  git clone --quiet --branch supplier/mirror "$int_remote" "$dir"
  git -C "$dir" remote add gerrit "$target"
  set_bootstrap_access "$project" add
  if ! git -C "$dir" push gerrit HEAD:refs/heads/main >/dev/null; then
    set_bootstrap_access "$project" remove || true
    die "failed to seed Gerrit main: $project"
  fi
  set_bootstrap_access "$project" remove
  log "Seeded Gerrit main: $project"
}

while IFS='|' read -r repo_name path; do
  ensure_project "$path"
  seed_gerrit_project "$path" "$repo_name"
done < <(repo_specs)

date -Iseconds >"$STATE_DIR/gerrit-setup-complete"
log "Gerrit setup completed"
