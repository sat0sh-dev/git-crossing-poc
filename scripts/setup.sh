#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"
load_env
require_base_tools
mkdir -p "$STATE_DIR" "$WORK_DIR"

log "Starting Int Gitea, Ext Gitea, Supplier Gerrit, and Git Observer"
if [[ "${OFFLINE_MODE:-false}" == "true" ]]; then
  compose up -d --no-build
else
  compose up -d
fi
wait_http "Int Gitea" "$INT_URL/api/healthz"
wait_http "Ext Gitea" "$EXT_URL/api/healthz"
wait_http "Supplier Gerrit" "$GERRIT_URL/config/server/version"
wait_http "Git Observer" "$OBSERVER_URL/api/health"

create_gitea_admin() {
  local container=$1
  local output
  if output=$(podman exec "$container" gitea admin user create \
      --config /etc/gitea/app.ini \
      --username "$GITEA_ADMIN_USER" \
      --password "$GITEA_ADMIN_PASSWORD" \
      --email "$GITEA_ADMIN_EMAIL" \
      --admin \
      --must-change-password=false 2>&1); then
    log "Created Gitea administrator in $container"
  elif grep -qiE 'already exists|already been taken' <<<"$output"; then
    log "Gitea administrator already exists in $container"
  else
    echo "$output" >&2
    die "failed to create Gitea administrator in $container"
  fi
}

ensure_org() {
  local base_url=$1
  local encoded
  encoded=$(urlencode "$GITEA_ORG")
  if gitea_api "$base_url" GET "/api/v1/orgs/$encoded" >/dev/null 2>&1; then
    return 0
  fi
  gitea_api "$base_url" POST /api/v1/orgs \
    "$(jq -nc --arg username "$GITEA_ORG" --arg visibility "$GITEA_ORG_VISIBILITY" \
      '{username:$username,visibility:$visibility}')" >/dev/null
  log "Created organization $GITEA_ORG at $base_url"
}

ensure_repo() {
  local base_url=$1
  local repo_name=$2
  local encoded_org encoded_repo
  encoded_org=$(urlencode "$GITEA_ORG")
  encoded_repo=$(urlencode "$repo_name")
  if gitea_api "$base_url" GET "/api/v1/repos/$encoded_org/$encoded_repo" >/dev/null 2>&1; then
    return 0
  fi
  gitea_api "$base_url" POST "/api/v1/orgs/$encoded_org/repos" \
    "$(jq -nc --arg name "$repo_name" --argjson private "$GITEA_REPOSITORY_PRIVATE" \
      '{name:$name,private:$private,default_branch:"main",auto_init:false}')" >/dev/null
  log "Created repository $GITEA_ORG/$repo_name at $base_url"
}

seed_product_repo() {
  local repo_name=$1
  local seed_dir="$WORK_DIR/setup/$repo_name"
  local fixture="$POC_ROOT/fixtures/$repo_name"
  local int_remote ext_remote
  int_remote=$(git_url "$INT_URL" "$repo_name")
  ext_remote=$(git_url "$EXT_URL" "$repo_name")
  if git ls-remote --exit-code "$int_remote" refs/heads/supplier/mirror >/dev/null 2>&1; then
    log "Baseline already exists: $repo_name"
    return 0
  fi
  rm -rf "$seed_dir"
  mkdir -p "$seed_dir"
  cp -R "$fixture/." "$seed_dir/"
  git -C "$seed_dir" init --initial-branch=main >/dev/null
  git -C "$seed_dir" config user.name "$SUPPLIER_DEVELOPER_NAME"
  git -C "$seed_dir" config user.email "$SUPPLIER_DEVELOPER_EMAIL"
  git -C "$seed_dir" add .
  git -C "$seed_dir" commit -m "Initial supplier baseline" >/dev/null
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
  int_remote=$(git_url "$INT_URL" "$repo_name")
  ext_remote=$(git_url "$EXT_URL" "$repo_name")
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

create_gitea_admin poc-int-gitea
create_gitea_admin poc-ext-gitea
ensure_org "$INT_URL"
ensure_org "$EXT_URL"

while read -r repo_name; do
  ensure_repo "$INT_URL" "$repo_name"
  ensure_repo "$EXT_URL" "$repo_name"
done < <(repo_names)
for metadata_repo in manifests handoff-control; do
  ensure_repo "$INT_URL" "$metadata_repo"
  ensure_repo "$EXT_URL" "$metadata_repo"
done

while read -r repo_name; do
  seed_product_repo "$repo_name"
done < <(repo_names)
generated_manifests="$WORK_DIR/generated/manifests"
"$POC_ROOT/scripts/render-manifest.py" \
  --repositories "$REPOSITORY_CONFIG" \
  --int-url "$INT_URL" \
  --org "$GITEA_ORG" \
  --output "$generated_manifests/default.xml"
seed_metadata_repo manifests "$generated_manifests"
seed_metadata_repo handoff-control "$POC_ROOT/handoff-control"

cat >"$STATE_DIR/setup-complete" <<EOF
created_at=$(date -Iseconds)
int_url=$INT_URL
ext_url=$EXT_URL
gerrit_url=$GERRIT_URL
EOF

log "Gitea setup completed"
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
