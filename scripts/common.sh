#!/usr/bin/env bash
set -euo pipefail

POC_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
STATE_DIR="$POC_ROOT/.state"
WORK_DIR="$POC_ROOT/work"
REPOSITORY_CONFIG="$POC_ROOT/config/repositories.conf"

die() {
  echo "ERROR: $*" >&2
  exit 1
}

log() {
  echo "[$(date '+%H:%M:%S')] $*"
}

record_event() {
  local actor=$1 action=$2 server=$3 repository=$4 ref=$5
  local old_commit=${6:-} new_commit=${7:-} change_id=${8:-} handoff_id=${9:-}
  mkdir -p "$STATE_DIR"
  jq -nc \
    --arg timestamp "$(date -Iseconds)" \
    --arg actor "$actor" \
    --arg action "$action" \
    --arg server "$server" \
    --arg repository "$repository" \
    --arg ref "$ref" \
    --arg old_commit "$old_commit" \
    --arg new_commit "$new_commit" \
    --arg change_id "$change_id" \
    --arg handoff_id "$handoff_id" \
    '{timestamp:$timestamp,actor:$actor,action:$action,server:$server,
      repository:$repository,ref:$ref,old_commit:$old_commit,new_commit:$new_commit,
      change_id:$change_id,handoff_id:$handoff_id}' >>"$STATE_DIR/events.jsonl"
}

load_env() {
  "$POC_ROOT/scripts/init-config.sh" >/dev/null
  set -a
  # shellcheck disable=SC1091
  source "$POC_ROOT/.env"
  set +a

  POC_HOST=${POC_HOST:-localhost}
  OFFLINE_MODE=${OFFLINE_MODE:-false}
  OBSERVER_IMAGE=${OBSERVER_IMAGE:-localhost/git-crossing-observer:0.1}
  GITEA_ORG_VISIBILITY=${GITEA_ORG_VISIBILITY:-private}
  GITEA_REPOSITORY_PRIVATE=${GITEA_REPOSITORY_PRIVATE:-true}
  export POC_HOST OFFLINE_MODE OBSERVER_IMAGE GITEA_ORG_VISIBILITY GITEA_REPOSITORY_PRIVATE

  GITEA_URL="http://${POC_HOST}:${GITEA_HTTP_PORT}"
  INT_URL="$GITEA_URL"
  EXT_URL="$GITEA_URL"
  GERRIT_URL="http://${POC_HOST}:${GERRIT_HTTP_PORT}"
  OBSERVER_URL="http://${POC_HOST}:${OBSERVER_HTTP_PORT}"
  export GITEA_URL INT_URL EXT_URL GERRIT_URL OBSERVER_URL
}

ensure_podman_service() {
  mkdir -p "$STATE_DIR"
  local socket="$STATE_DIR/podman.sock"
  local pid_file="$STATE_DIR/podman-service.pid"
  if [[ -S "$socket" ]] && DOCKER_HOST="unix://$socket" curl --silent --fail \
      --unix-socket "$socket" http://d/_ping >/dev/null 2>&1; then
    export DOCKER_HOST="unix://$socket"
    return 0
  fi
  rm -f "$socket"
  log "Starting local Podman API service"
  podman system service --time=0 "unix://$socket" >"$STATE_DIR/podman-service.log" 2>&1 &
  echo $! >"$pid_file"
  local i
  for ((i = 1; i <= 50; i++)); do
    if [[ -S "$socket" ]] && curl --silent --fail --unix-socket "$socket" \
        http://d/_ping >/dev/null 2>&1; then
      export DOCKER_HOST="unix://$socket"
      return 0
    fi
    sleep 0.1
  done
  die "Podman API service did not start; see $STATE_DIR/podman-service.log"
}

compose() {
  ensure_podman_service
  DOCKER_HOST="$DOCKER_HOST" podman compose --env-file "$POC_ROOT/.env" \
    -f "$POC_ROOT/compose.yaml" "$@"
}

wait_http() {
  local name=$1
  local url=$2
  local attempts=${3:-90}
  local i
  for ((i = 1; i <= attempts; i++)); do
    if curl --silent --fail --output /dev/null "$url"; then
      log "$name is ready: $url"
      return 0
    fi
    sleep 2
  done
  die "$name did not become ready: $url"
}

urlencode() {
  python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$1"
}

gitea_api() {
  local base_url=$1
  local method=$2
  local path=$3
  local data=${4:-}
  local args=(--silent --show-error --fail-with-body --user "${GITEA_ADMIN_USER}:${GITEA_ADMIN_PASSWORD}" --request "$method")
  if [[ -n "$data" ]]; then
    args+=(--header 'Content-Type: application/json' --data "$data")
  fi
  curl "${args[@]}" "${base_url}${path}"
}

gerrit_api() {
  local method=$1
  local path=$2
  local data=${3:-}
  [[ -n "${GERRIT_ADMIN_USER:-}" ]] || die "GERRIT_ADMIN_USER is not set in .env"
  [[ -n "${GERRIT_ADMIN_TOKEN:-}" ]] || die "GERRIT_ADMIN_TOKEN is not set in .env"
  local args=(--silent --show-error --fail-with-body --user "${GERRIT_ADMIN_USER}:${GERRIT_ADMIN_TOKEN}" --request "$method")
  if [[ -n "$data" ]]; then
    args+=(--header 'Content-Type: application/json' --data "$data")
  fi
  curl "${args[@]}" "$GERRIT_URL/a$path"
}

strip_gerrit_xssi() {
  sed '1d'
}

gerrit_git_url() {
  local project=$1
  local credentials="${GERRIT_ADMIN_USER}:$(urlencode "$GERRIT_ADMIN_TOKEN")@"
  echo "${GERRIT_URL/http:\/\//http:\/\/${credentials}}/a/${project}"
}

repo_specs() {
  [[ -f "$REPOSITORY_CONFIG" ]] || die "repository config not found: $REPOSITORY_CONFIG"
  awk 'NF && $1 !~ /^#/ {print}' "$REPOSITORY_CONFIG"
}

repo_names() {
  while IFS='|' read -r name _path; do
    echo "$name"
  done < <(repo_specs)
}

repo_path_for() {
  local wanted=$1
  local name path
  while IFS='|' read -r name path; do
    if [[ "$name" == "$wanted" ]]; then
      echo "$path"
      return 0
    fi
  done < <(repo_specs)
  return 1
}

gitea_role_credentials() {
  case $1 in
    admin) printf '%s|%s\n' "$GITEA_ADMIN_USER" "$GITEA_ADMIN_PASSWORD" ;;
    company) printf '%s|%s\n' "$COMPANY_DEVELOPER_USER" "$COMPANY_DEVELOPER_PASSWORD" ;;
    maintainer) printf '%s|%s\n' "$GIT_MAINTAINER_USER" "$GIT_MAINTAINER_PASSWORD" ;;
    supplier) printf '%s|%s\n' "$SUPPLIER_DEVELOPER_USER" "$SUPPLIER_DEVELOPER_PASSWORD" ;;
    *) die "unknown Gitea role: $1" ;;
  esac
}

gitea_git_url() {
  local role=$1 org=$2 repo_name=$3
  printf '%s%s.git\n' "$(gitea_org_url "$role" "$org")" "$repo_name"
}

gitea_org_url() {
  local role=$1 org=$2 user password
  IFS='|' read -r user password < <(gitea_role_credentials "$role")
  local credentials="${user}:$(urlencode "$password")@"
  echo "${GITEA_URL/http:\/\//http:\/\/${credentials}}/${org}/"
}

int_git_url() {
  gitea_git_url "$1" "$INT_GITEA_ORG" "$2"
}

ext_git_url() {
  gitea_git_url "$1" "$EXT_GITEA_ORG" "$2"
}

ensure_clean_dir() {
  local dir=$1
  mkdir -p "$dir"
  if [[ -n "$(find "$dir" -mindepth 1 -maxdepth 1 -print -quit)" ]]; then
    die "directory is not empty: $dir"
  fi
}

change_id_for() {
  local seed=$1
  printf 'I%s\n' "$(printf '%s' "$seed" | git hash-object --stdin)"
}

require_command() {
  command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"
}

require_base_tools() {
  require_command podman
  require_command git
  require_command curl
  require_command jq
  require_command python3
  require_command repo
}
