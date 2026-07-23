#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"
load_env
require_base_tools

usage() {
  cat <<'EOF'
Usage:
  git-maintainer.sh prepare-handoff HANDOFF-YYYY-NNN FEATURE-ID [YYMMDD-NN]
  git-maintainer.sh accept-return HANDOFF-YYYY-NNN RETURN-BRANCH
EOF
}

prepare_handoff() {
  local handoff_id=$1
  local feature_id=$2
  local sequence=${3:-$(date '+%y%m%d')-01}
  [[ "$handoff_id" =~ ^HANDOFF-[0-9]{4}-[0-9]{3}$ ]] || die "invalid Handoff ID: $handoff_id"
  local feature_branch="nml/feature/$feature_id"
  local staging_branch="nml/staging_to_${SUPPLIER_CODE}/$sequence"
  local handoff_branch="nml/to_${SUPPLIER_CODE}/$sequence"
  local workspace="$WORK_DIR/git-maintainer/$handoff_id"
  local entries="$workspace/repositories.jsonl"
  local manifest="$workspace/handoff/$handoff_id.yaml"

  rm -rf "$workspace"
  mkdir -p "$workspace/handoff"
  : >"$entries"

  while IFS='|' read -r repo_name path; do
    local repo_dir="$workspace/repos/$repo_name"
    local int_remote ext_remote commits change_ids handoff_commit
    int_remote=$(int_git_url maintainer "$repo_name")
    ext_remote=$(ext_git_url maintainer "$repo_name")
    git clone --quiet "$int_remote" "$repo_dir"
    git -C "$repo_dir" config user.name "$GIT_MAINTAINER_NAME"
    git -C "$repo_dir" config user.email "$GIT_MAINTAINER_EMAIL"
    git -C "$repo_dir" checkout -B "$staging_branch" "origin/${SUPPLIER_CODE}/mirror"
    commits=$(git -C "$repo_dir" rev-list --reverse "origin/${SUPPLIER_CODE}/mirror..origin/$feature_branch")
    [[ -n "$commits" ]] || die "no feature commits found: $repo_name $feature_branch"
    while read -r commit; do
      git -C "$repo_dir" cherry-pick "$commit" >/dev/null
    done <<<"$commits"
    change_ids=$(git -C "$repo_dir" log --format=%B "origin/${SUPPLIER_CODE}/mirror..HEAD" \
      | sed -n 's/^Change-Id:[[:space:]]*\(I[0-9a-f]\{40\}\)$/\1/p')
    [[ -n "$change_ids" ]] || die "Change-Id missing after staging: $repo_name"
    handoff_commit=$(git -C "$repo_dir" rev-parse HEAD)
    git -C "$repo_dir" push origin "HEAD:refs/heads/$staging_branch" >/dev/null
    record_event "$GIT_MAINTAINER_NAME" staging-push int "$path" "$staging_branch" "" "$handoff_commit" "$(head -n1 <<<"$change_ids")" "$handoff_id"
    git -C "$repo_dir" remote add ext "$ext_remote"
    if git ls-remote --exit-code ext "refs/heads/$handoff_branch" >/dev/null 2>&1; then
      die "handoff branch already exists; use a new sequence: $handoff_branch"
    fi
    git -C "$repo_dir" push ext "HEAD:refs/heads/$handoff_branch" >/dev/null
    record_event "$GIT_MAINTAINER_NAME" publish-handoff ext "$path" "$handoff_branch" "" "$handoff_commit" "$(head -n1 <<<"$change_ids")" "$handoff_id"
    jq -nc \
      --arg name "$repo_name" \
      --arg path "$path" \
      --arg handoff_commit "$handoff_commit" \
      --argjson change_ids "$(printf '%s\n' "$change_ids" | jq -R . | jq -s .)" \
      '{name:$name,path:$path,handoff_commit:$handoff_commit,change_ids:$change_ids}' >>"$entries"
    log "Published $handoff_branch: $path"
  done < <(repo_specs)

  jq -s \
    --arg handoff_id "$handoff_id" \
    --arg branch "$handoff_branch" \
    '{schema_version:1,handoff_id:$handoff_id,branch:$branch,status:"handed_off",repositories:.}' \
    "$entries" >"$manifest"
  "$POC_ROOT/scripts/validate-manifest.py" "$manifest"

  local control_dir="$workspace/control"
  git clone --quiet "$(ext_git_url maintainer handoff-control)" "$control_dir"
  git -C "$control_dir" checkout -B "$handoff_branch" origin/main
  mkdir -p "$control_dir/handoff"
  cp "$manifest" "$control_dir/handoff/$handoff_id.yaml"
  git -C "$control_dir" config user.name "$GIT_MAINTAINER_NAME"
  git -C "$control_dir" config user.email "$GIT_MAINTAINER_EMAIL"
  git -C "$control_dir" add "handoff/$handoff_id.yaml"
  git -C "$control_dir" commit -m "Record $handoff_id" >/dev/null
  git -C "$control_dir" push origin "HEAD:refs/heads/$handoff_branch" >/dev/null

  log "Handoff prepared: $handoff_id ($handoff_branch)"
  echo "$handoff_branch" >"$STATE_DIR/last-handoff-branch"
  echo "$handoff_id" >"$STATE_DIR/last-handoff-id"
}

accept_return() {
  local handoff_id=$1
  local return_branch=$2
  local workspace="$WORK_DIR/git-maintainer/return-$handoff_id"
  local manifest="$workspace/control/return/$handoff_id.yaml"
  rm -rf "$workspace"
  mkdir -p "$workspace"
  git clone --quiet --branch "$return_branch" "$(ext_git_url maintainer handoff-control)" "$workspace/control"
  [[ -f "$manifest" ]] || die "return manifest not found: $manifest"
  "$POC_ROOT/scripts/validate-manifest.py" --return "$manifest"

  local count
  count=$(jq '.repositories | length' "$manifest")
  local i
  for ((i = 0; i < count; i++)); do
    local repo_name submitted_commit path repo_dir
    repo_name=$(jq -r ".repositories[$i].name" "$manifest")
    path=$(jq -r ".repositories[$i].path" "$manifest")
    submitted_commit=$(jq -r ".repositories[$i].submitted_commit" "$manifest")
    repo_dir="$workspace/repos/$repo_name"
    git clone --quiet --branch "$return_branch" "$(ext_git_url maintainer "$repo_name")" "$repo_dir"
    [[ "$(git -C "$repo_dir" rev-parse HEAD)" == "$submitted_commit" ]] \
      || die "return tip mismatch: $path"
    while read -r change_id; do
      git -C "$repo_dir" log --format=%B -n 20 | grep -q "^Change-Id: $change_id$" \
        || die "returned Change-Id not found: $path $change_id"
    done < <(jq -r ".repositories[$i].change_ids[]" "$manifest")
  done

  # Validate all repositories before changing any mirror branch.
  for ((i = 0; i < count; i++)); do
    local repo_name submitted_commit repo_dir int_remote
    repo_name=$(jq -r ".repositories[$i].name" "$manifest")
    submitted_commit=$(jq -r ".repositories[$i].submitted_commit" "$manifest")
    repo_dir="$workspace/repos/$repo_name"
    int_remote=$(int_git_url maintainer "$repo_name")
    git -C "$repo_dir" remote add int "$int_remote"
    git -C "$repo_dir" push int "$submitted_commit:refs/heads/${SUPPLIER_CODE}/mirror" >/dev/null
    record_event "$GIT_MAINTAINER_NAME" mirror-update int "$(jq -r ".repositories[$i].path" "$manifest")" "${SUPPLIER_CODE}/mirror" "" "$submitted_commit" "$(jq -r ".repositories[$i].change_ids[0]" "$manifest")" "$handoff_id"
    log "Updated mirror: $repo_name"
  done
  log "Return accepted: $handoff_id"
}

case ${1:-} in
  prepare-handoff)
    [[ $# -ge 3 && $# -le 4 ]] || { usage; exit 2; }
    prepare_handoff "$2" "$3" "${4:-}"
    ;;
  accept-return)
    [[ $# -eq 3 ]] || { usage; exit 2; }
    accept_return "$2" "$3"
    ;;
  *)
    usage
    exit 2
    ;;
esac
