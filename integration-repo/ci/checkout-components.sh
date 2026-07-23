#!/usr/bin/env bash
set -euo pipefail

: "${CI_GITEA_USER:?CI_GITEA_USER is required}"
: "${CI_GITEA_PASSWORD:?CI_GITEA_PASSWORD is required}"
: "${CI_GITEA_ORG:?CI_GITEA_ORG is required}"
: "${GITEA_INTERNAL_URL:?GITEA_INTERNAL_URL is required}"

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
component_root="$root/components"
rm -rf "$component_root"
mkdir -p "$component_root"

while IFS='|' read -r repository revision _path; do
  [[ -n "$repository" && "$repository" != \#* ]] || continue
  remote="${GITEA_INTERNAL_URL/http:\/\//http://${CI_GITEA_USER}:${CI_GITEA_PASSWORD}@}"
  remote="$remote/$CI_GITEA_ORG/$repository.git"
  git clone --quiet --depth 1 --branch "$revision" "$remote" "$component_root/$repository"
  printf '%-32s %s\n' "$repository" \
    "$(git -C "$component_root/$repository" rev-parse HEAD)"
done <"$root/components.conf"
