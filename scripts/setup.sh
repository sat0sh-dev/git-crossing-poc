#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"
load_env
require_base_tools
mkdir -p "$STATE_DIR" "$WORK_DIR"

[[ "$GITEA_ORG_VISIBILITY" == private ]] \
  || die "single-Gitea access isolation requires GITEA_ORG_VISIBILITY=private"
[[ "$GITEA_REPOSITORY_PRIVATE" == true ]] \
  || die "single-Gitea access isolation requires GITEA_REPOSITORY_PRIVATE=true"

log "Starting one Gitea (Int/Ext organizations), Supplier Gerrit, and Git Observer"
if [[ "${OFFLINE_MODE:-false}" == "true" ]]; then
  compose up -d --no-build --remove-orphans
else
  compose up -d --remove-orphans
fi
wait_http "Gitea" "$GITEA_URL/api/healthz"
wait_http "Supplier Gerrit" "$GERRIT_URL/config/server/version"
wait_http "Git Observer" "$OBSERVER_URL/api/health"

ensure_gitea_user() {
  local container=$1 username=$2 password=$3 email=$4 admin=${5:-false}
  local output
  local args=(podman exec "$container" gitea admin user create \
      --config /etc/gitea/app.ini \
      --username "$username" \
      --password "$password" \
      --email "$email" \
      --must-change-password=false)
  [[ "$admin" == true ]] && args+=(--admin)
  if output=$("${args[@]}" 2>&1); then
    log "Created Gitea user: $username"
  elif grep -qiE 'already exists|already been taken' <<<"$output"; then
    log "Gitea user already exists: $username"
  else
    echo "$output" >&2
    die "failed to create Gitea administrator in $container"
  fi
}

ensure_org() {
  local base_url=$1
  local org=$2
  local encoded
  encoded=$(urlencode "$org")
  if gitea_api "$base_url" GET "/api/v1/orgs/$encoded" >/dev/null 2>&1; then
    return 0
  fi
  gitea_api "$base_url" POST /api/v1/orgs \
    "$(jq -nc --arg username "$org" --arg visibility "$GITEA_ORG_VISIBILITY" \
      '{username:$username,visibility:$visibility}')" >/dev/null
  log "Created organization $org"
}

ensure_repo() {
  local base_url=$1
  local org=$2
  local repo_name=$3
  local encoded_org encoded_repo
  encoded_org=$(urlencode "$org")
  encoded_repo=$(urlencode "$repo_name")
  if gitea_api "$base_url" GET "/api/v1/repos/$encoded_org/$encoded_repo" >/dev/null 2>&1; then
    return 0
  fi
  gitea_api "$base_url" POST "/api/v1/orgs/$encoded_org/repos" \
    "$(jq -nc --arg name "$repo_name" --argjson private "$GITEA_REPOSITORY_PRIVATE" \
      '{name:$name,private:$private,default_branch:"main",auto_init:false}')" >/dev/null
  log "Created private repository $org/$repo_name"
}

ensure_team() {
  local org=$1 name=$2 permission=$3 member=$4
  local encoded_org team_id payload
  encoded_org=$(urlencode "$org")
  team_id=$(gitea_api "$GITEA_URL" GET "/api/v1/orgs/$encoded_org/teams" \
    | jq -r --arg name "$name" '.[] | select(.name == $name) | .id' | head -n1)
  if [[ -z "$team_id" ]]; then
    payload=$(jq -nc --arg name "$name" --arg permission "$permission" \
      '{name:$name,permission:$permission,includes_all_repositories:true,can_create_org_repo:false,
        units:["repo.code","repo.issues","repo.pulls","repo.wiki","repo.packages",
          "repo.actions","repo.releases","repo.projects"]}')
    team_id=$(gitea_api "$GITEA_URL" POST "/api/v1/orgs/$encoded_org/teams" "$payload" | jq -r '.id')
    log "Created team: $org/$name ($permission)"
  fi
  gitea_api "$GITEA_URL" PUT "/api/v1/teams/$team_id/members/$(urlencode "$member")" >/dev/null
  log "Ensured team member: $org/$name <- $member"
}

seed_product_repo() {
  local repo_name=$1
  local seed_dir="$WORK_DIR/setup/$repo_name"
  local fixture="$POC_ROOT/fixtures/$repo_name"
  local int_remote ext_remote path gerrit_remote
  int_remote=$(int_git_url admin "$repo_name")
  ext_remote=$(ext_git_url admin "$repo_name")
  path=$(repo_path_for "$repo_name")
  gerrit_remote=$(gerrit_git_url "$path")
  if git ls-remote --exit-code "$int_remote" refs/heads/supplier/mirror >/dev/null 2>&1; then
    log "Baseline already exists: $repo_name"
    return 0
  fi
  rm -rf "$seed_dir"
  if [[ -n "${GERRIT_ADMIN_TOKEN:-}" ]] && \
      git ls-remote --exit-code "$gerrit_remote" refs/heads/main >/dev/null 2>&1; then
    git clone --quiet --branch main "$gerrit_remote" "$seed_dir"
    git -C "$seed_dir" remote remove origin
    log "Using current Gerrit main as baseline: $repo_name"
  else
    mkdir -p "$seed_dir"
    cp -R "$fixture/." "$seed_dir/"
    git -C "$seed_dir" init --initial-branch=main >/dev/null
    git -C "$seed_dir" config user.name "$SUPPLIER_DEVELOPER_NAME"
    git -C "$seed_dir" config user.email "$SUPPLIER_DEVELOPER_EMAIL"
    git -C "$seed_dir" add .
    git -C "$seed_dir" commit -m "Initial supplier baseline" >/dev/null
  fi
  git -C "$seed_dir" branch supplier/mirror
  git -C "$seed_dir" remote add int "$int_remote"
  git -C "$seed_dir" remote add ext "$ext_remote"
  git -C "$seed_dir" push int main supplier/mirror >/dev/null
  git -C "$seed_dir" push ext main >/dev/null
  log "Seeded baseline: $repo_name"
}

seed_metadata_repo() {
  local repo_name=$1
  local source_dir=$2
  local seed_dir="$WORK_DIR/setup/$repo_name"
  local int_remote ext_remote
  int_remote=$(int_git_url admin "$repo_name")
  ext_remote=$(ext_git_url admin "$repo_name")
  if git ls-remote --exit-code "$int_remote" refs/heads/main >/dev/null 2>&1; then
    return 0
  fi
  rm -rf "$seed_dir"
  mkdir -p "$seed_dir"
  cp -R "$source_dir/." "$seed_dir/"
  git -C "$seed_dir" init --initial-branch=main >/dev/null
  git -C "$seed_dir" config user.name "$GIT_MAINTAINER_NAME"
  git -C "$seed_dir" config user.email "$GIT_MAINTAINER_EMAIL"
  git -C "$seed_dir" add .
  git -C "$seed_dir" commit -m "Initialize $repo_name" >/dev/null
  git -C "$seed_dir" remote add int "$int_remote"
  git -C "$seed_dir" remote add ext "$ext_remote"
  git -C "$seed_dir" push int main >/dev/null
  git -C "$seed_dir" push ext main >/dev/null
  log "Seeded metadata repository: $repo_name"
}

ensure_gitea_user poc-gitea "$GITEA_ADMIN_USER" "$GITEA_ADMIN_PASSWORD" "$GITEA_ADMIN_EMAIL" true
ensure_gitea_user poc-gitea "$COMPANY_DEVELOPER_USER" "$COMPANY_DEVELOPER_PASSWORD" "$COMPANY_DEVELOPER_EMAIL"
ensure_gitea_user poc-gitea "$GIT_MAINTAINER_USER" "$GIT_MAINTAINER_PASSWORD" "$GIT_MAINTAINER_EMAIL"
ensure_gitea_user poc-gitea "$SUPPLIER_DEVELOPER_USER" "$SUPPLIER_DEVELOPER_PASSWORD" "$SUPPLIER_DEVELOPER_EMAIL"
ensure_gitea_user poc-gitea "$ACTIONS_BOT_USER" "$ACTIONS_BOT_PASSWORD" "$ACTIONS_BOT_EMAIL"
ensure_org "$GITEA_URL" "$INT_GITEA_ORG"
ensure_org "$GITEA_URL" "$EXT_GITEA_ORG"

while read -r repo_name; do
  ensure_repo "$GITEA_URL" "$INT_GITEA_ORG" "$repo_name"
  ensure_repo "$GITEA_URL" "$EXT_GITEA_ORG" "$repo_name"
done < <(repo_names)
for metadata_repo in manifests handoff-control; do
  ensure_repo "$GITEA_URL" "$INT_GITEA_ORG" "$metadata_repo"
  ensure_repo "$GITEA_URL" "$EXT_GITEA_ORG" "$metadata_repo"
done

ensure_team "$INT_GITEA_ORG" company-developers write "$COMPANY_DEVELOPER_USER"
ensure_team "$INT_GITEA_ORG" git-maintainers admin "$GIT_MAINTAINER_USER"
ensure_team "$EXT_GITEA_ORG" git-maintainers admin "$GIT_MAINTAINER_USER"
ensure_team "$EXT_GITEA_ORG" supplier-developers write "$SUPPLIER_DEVELOPER_USER"

while read -r repo_name; do
  seed_product_repo "$repo_name"
done < <(repo_names)
generated_manifests="$WORK_DIR/generated/manifests"
"$POC_ROOT/scripts/render-manifest.py" \
  --repositories "$REPOSITORY_CONFIG" \
  --int-url "$INT_URL" \
  --org "$INT_GITEA_ORG" \
  --output "$generated_manifests/default.xml"
seed_metadata_repo manifests "$generated_manifests"
seed_metadata_repo handoff-control "$POC_ROOT/handoff-control"

cat >"$STATE_DIR/setup-complete" <<EOF
created_at=$(date -Iseconds)
gitea_url=$GITEA_URL
int_org=$INT_GITEA_ORG
ext_org=$EXT_GITEA_ORG
gerrit_url=$GERRIT_URL
EOF

log "Gitea setup completed"
"$POC_ROOT/scripts/setup-actions.sh"
if [[ -z "${GERRIT_ADMIN_USER:-}" || -z "${GERRIT_ADMIN_TOKEN:-}" ]]; then
  cat <<EOF

Gerrit one-time token setup is required:
  1. Open $GERRIT_URL and click "Sign In" / "Become".
  2. Choose the existing "admin" account.
  3. Create an HTTP authentication token in Settings.
  4. Put the token into GERRIT_ADMIN_TOKEN in $POC_ROOT/.env.
  5. Run: ./scripts/setup-gerrit.sh
EOF
else
  "$POC_ROOT/scripts/setup-gerrit.sh"
fi
