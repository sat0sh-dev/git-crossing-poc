#!/usr/bin/env bash
set -euo pipefail

# Run this on an internet-connected preparation machine.
# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"
load_env
require_command podman

output=${1:-"$POC_ROOT/dist/git-crossing-images.tar"}
mkdir -p "$(dirname "$output")"

log "Pulling server images"
podman pull "$GITEA_IMAGE"
podman pull "$GERRIT_IMAGE"
podman pull "$ACT_RUNNER_IMAGE"
podman pull "$ACTIONS_TOOLCHAIN_IMAGE"

log "Building Observer image"
podman build --file "$POC_ROOT/observer/Containerfile" \
  --tag "$OBSERVER_IMAGE" "$POC_ROOT/observer"

log "Building Actions runner image"
podman build --file "$POC_ROOT/runner/Containerfile" \
  --build-arg "ACT_RUNNER_IMAGE=$ACT_RUNNER_IMAGE" \
  --build-arg "ACTIONS_TOOLCHAIN_IMAGE=$ACTIONS_TOOLCHAIN_IMAGE" \
  --tag "$ACTIONS_RUNNER_IMAGE" "$POC_ROOT/runner"

log "Writing image bundle: $output"
podman save --format docker-archive --output "$output" \
  "$GITEA_IMAGE" "$GERRIT_IMAGE" "$OBSERVER_IMAGE" "$ACTIONS_RUNNER_IMAGE"
(cd "$(dirname "$output")" && sha256sum "$(basename "$output")" >"$(basename "$output").sha256")

log "Image bundle created"
ls -lh "$output" "$output.sha256"
