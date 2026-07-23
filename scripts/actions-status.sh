#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"
load_env

echo "Runner:"
gitea_api "$GITEA_URL" GET /api/v1/admin/actions/runners \
  | jq -r '.runners[]? | "  \(.name): \(.status) [\(.labels | map(.name) | join(", "))]"'

echo
echo "Latest workflow runs:"
for repo_name in $(repo_names) integration; do
  gitea_api "$GITEA_URL" GET \
    "/api/v1/repos/$(urlencode "$INT_GITEA_ORG")/$(urlencode "$repo_name")/actions/tasks?limit=1" \
    | jq -r --arg repo "$repo_name" \
      'if (.workflow_runs | length) == 0 then
         "  \($repo): no run"
       else
         .workflow_runs[0] | "  \($repo): \(.status) · \(.name) · run #\(.run_number)"
       end'
done

echo
echo "Actions UI: $GITEA_URL/$INT_GITEA_ORG/integration/actions"
