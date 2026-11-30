#!/usr/bin/env bash
# Promote an image digest to an environment = one Git commit that Argo CD syncs.
#
#   scripts/promote.sh <staging|prod> <sha256:digest> <version> [--push]
#
# Prints the promotion commit SHA on stdout (CI keeps it for the rollback step).
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

env="$(short_env "${1:?env}")"
digest="${2:?digest}"
version="${3:?version}"
push="${4:-}"

[[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "not a digest: $digest" >&2; exit 2; }

if [[ "$(current_digest "$env")" == "$digest" ]]; then
  echo "$env already runs $digest; nothing to promote" >&2
  git rev-parse HEAD
  exit 0
fi

set_digest "$env" "$digest"
bot_identity
git add "$(overlay_dir "$env")/kustomization.yaml"
git commit -q -m "deploy($env): checkout $version" -m "image: $digest" \
  -m "Promoted by ${GITHUB_WORKFLOW:-manual}${GITHUB_RUN_ID:+ run $GITHUB_RUN_ID}. Roll back: scripts/rollback.sh $env" >&2

[[ "$push" == "--push" ]] && push_with_retry >&2
git rev-parse HEAD
