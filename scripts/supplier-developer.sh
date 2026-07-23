#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"
load_env
require_base_tools

handoff_id=${1:-}
handoff_branch=${2:-}
return_sequence=${3:-$(date '+%y%m%d')-01}
[[ -n "$handoff_id" && -n "$handoff_branch" ]] \
  || die "usage: supplier-developer.sh HANDOFF-YYYY-NNN HANDOFF-BRANCH [YYMMDD-NN]"
[[ -n "${GERRIT_ADMIN_USER:-}" && -n "${GERRIT_ADMIN_TOKEN:-}" ]] \
  || die "complete Gerrit bootstrap and set credentials in .env"

return_branch="${SUPPLIER_CODE}/to_nml/$return_sequence"
workspace="$WORK_DIR/supplier-developer/$handoff_id"
handoff_manifest="$workspace/control/handoff/$handoff_id.yaml"
return_manifest="$workspace/return/$handoff_id.yaml"
rm -rf "$workspace"
mkdir -p "$workspace/return"

git clone --quiet --branch "$handoff_branch" "$(ext_git_url supplier handoff-control)" "$workspace/control"
[[ -f "$handoff_manifest" ]] || die "handoff manifest not found: $handoff_manifest"
"$POC_ROOT/scripts/validate-manifest.py" "$handoff_manifest"

cp "$handoff_manifest" "$return_manifest"
count=$(jq '.repositories | length' "$handoff_manifest")
for ((i = 0; i < count; i++)); do
  repo_name=$(jq -r ".repositories[$i].name" "$handoff_manifest")
  path=$(jq -r ".repositories[$i].path" "$handoff_manifest")
  project_encoded=$(urlencode "$path")
  repo_dir="$workspace/repos/$repo_name"
  git clone --quiet --branch "$handoff_branch" "$(ext_git_url supplier "$repo_name")" "$repo_dir"
  git -C "$repo_dir" config user.name "$SUPPLIER_DEVELOPER_NAME"
  git -C "$repo_dir" config user.email "$SUPPLIER_DEVELOPER_EMAIL"

  # Create a new Patch Set hash while preserving Author and Change-Id.
  git -C "$repo_dir" commit --amend --no-edit --date=now >/dev/null
  amended_commit=$(git -C "$repo_dir" rev-parse HEAD)
  original_commit=$(jq -r ".repositories[$i].handoff_commit" "$handoff_manifest")
  [[ "$amended_commit" != "$original_commit" ]] || die "hash did not change: $path"

  gerrit_remote=$(gerrit_git_url "$path")
  git -C "$repo_dir" remote add gerrit "$gerrit_remote"
  git -C "$repo_dir" push gerrit "HEAD:refs/for/main%topic=$handoff_id" >/dev/null
  record_event "$SUPPLIER_DEVELOPER_NAME" review-upload gerrit "$path" refs/for/main "$original_commit" "$amended_commit" "$(jq -r ".repositories[$i].change_ids[0]" "$handoff_manifest")" "$handoff_id"

  while read -r change_id; do
    change_json=$(gerrit_api GET "/changes/?q=change:$change_id&o=CURRENT_REVISION" | strip_gerrit_xssi)
    change_number=$(jq -r '.[0]._number // empty' <<<"$change_json")
    [[ -n "$change_number" ]] || die "Gerrit change not found: $change_id"
    gerrit_api POST "/changes/$change_number/revisions/current/review" \
      '{"message":"PoC supplier review","labels":{"Code-Review":2}}' >/dev/null
    gerrit_api POST "/changes/$change_number/submit" '{}' >/dev/null
    record_event "$SUPPLIER_DEVELOPER_NAME" submit gerrit "$path" main "$amended_commit" "" "$change_id" "$handoff_id"
    log "Submitted Gerrit change: $path $change_id"
  done < <(jq -r ".repositories[$i].change_ids[]" "$handoff_manifest")

  submitted_commit=$(gerrit_api GET "/projects/$project_encoded/branches/main" \
    | strip_gerrit_xssi | jq -r '.revision')
  git -C "$repo_dir" fetch --quiet gerrit main
  [[ "$(git -C "$repo_dir" rev-parse FETCH_HEAD)" == "$submitted_commit" ]] \
    || die "Gerrit main mismatch: $path"
  if git ls-remote --exit-code "$(ext_git_url supplier "$repo_name")" "refs/heads/$return_branch" >/dev/null 2>&1; then
    die "return branch already exists: $return_branch"
  fi
  git -C "$repo_dir" push "$(ext_git_url supplier "$repo_name")" \
    "FETCH_HEAD:refs/heads/$return_branch" >/dev/null
  record_event "$SUPPLIER_DEVELOPER_NAME" publish-return ext "$path" "$return_branch" "" "$submitted_commit" "$(jq -r ".repositories[$i].change_ids[0]" "$handoff_manifest")" "$handoff_id"
  temp_manifest="$return_manifest.tmp"
  jq --arg commit "$submitted_commit" ".repositories[$i].submitted_commit = \$commit" \
    "$return_manifest" >"$temp_manifest"
  mv "$temp_manifest" "$return_manifest"
done

temp_manifest="$return_manifest.tmp"
jq --arg branch "$return_branch" '.status="returned" | .branch=$branch' \
  "$return_manifest" >"$temp_manifest"
mv "$temp_manifest" "$return_manifest"
"$POC_ROOT/scripts/validate-manifest.py" --return "$return_manifest"

control_return="$workspace/control-return"
git clone --quiet "$(ext_git_url supplier handoff-control)" "$control_return"
git -C "$control_return" checkout -B "$return_branch" origin/main
mkdir -p "$control_return/return"
cp "$return_manifest" "$control_return/return/$handoff_id.yaml"
git -C "$control_return" config user.name "$SUPPLIER_DEVELOPER_NAME"
git -C "$control_return" config user.email "$SUPPLIER_DEVELOPER_EMAIL"
git -C "$control_return" add "return/$handoff_id.yaml"
git -C "$control_return" commit -m "Return $handoff_id" >/dev/null
git -C "$control_return" push origin "HEAD:refs/heads/$return_branch" >/dev/null

echo "$return_branch" >"$STATE_DIR/last-return-branch"
log "Supplier return completed: $handoff_id ($return_branch)"
