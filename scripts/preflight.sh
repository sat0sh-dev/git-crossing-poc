#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"
load_env

failed=0
for command in podman git curl jq python3 repo; do
  if command -v "$command" >/dev/null 2>&1; then
    printf 'OK   %-10s %s\n' "$command" "$(command -v "$command")"
  else
    printf 'NG   %-10s not found\n' "$command"
    failed=1
  fi
done

if compose version >/dev/null 2>&1; then
  echo "OK   podman compose provider"
else
  echo "NG   podman compose provider is unavailable"
  failed=1
fi

if [[ "$GITEA_REPOSITORY_PRIVATE" =~ ^(true|false)$ ]]; then
  echo "OK   repository visibility setting: private=$GITEA_REPOSITORY_PRIVATE"
else
  echo "NG   GITEA_REPOSITORY_PRIVATE must be true or false"
  failed=1
fi

if [[ "$GITEA_ADMIN_PASSWORD" == __*__ || -z "$GITEA_ADMIN_PASSWORD" ]]; then
  echo "NG   GITEA_ADMIN_PASSWORD is not initialized"
  failed=1
else
  echo "OK   Gitea administrator password is configured"
fi

if [[ "$ACTIONS_BOT_PASSWORD" == __*__ || -z "$ACTIONS_BOT_PASSWORD" ]]; then
  echo "NG   ACTIONS_BOT_PASSWORD is not initialized"
  failed=1
else
  echo "OK   Gitea Actions bot password is configured"
fi

if [[ "$GITEA_RUNNER_REGISTRATION_TOKEN" == __*__ || -z "$GITEA_RUNNER_REGISTRATION_TOKEN" ]]; then
  echo "NG   GITEA_RUNNER_REGISTRATION_TOKEN is not initialized"
  failed=1
else
  echo "OK   Gitea Actions runner token is configured"
fi

repo_count=$(repo_specs | wc -l | tr -d ' ')
if [[ "$repo_count" -gt 0 ]]; then
  echo "OK   repository inventory: $repo_count repositories"
else
  echo "NG   repository inventory is empty"
  failed=1
fi

printf '\nPublic endpoints configured for this host:\n'
printf '  Gitea:   %s\n  Int Org:  %s/%s\n  Ext Org:  %s/%s\n  Gerrit:   %s\n  Observer: %s\n' \
  "$GITEA_URL" "$GITEA_URL" "$INT_GITEA_ORG" "$GITEA_URL" "$EXT_GITEA_ORG" \
  "$GERRIT_URL" "$OBSERVER_URL"

exit "$failed"
