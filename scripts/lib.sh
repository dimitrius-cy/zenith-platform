#!/usr/bin/env bash
# Shared helpers for promote.sh / rollback.sh / health-gate.sh.
set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"

# env name used by GitHub environments -> directory name in gitops/
overlay_dir() {
  case "$1" in
    staging) echo "$REPO_ROOT/gitops/apps/checkout/overlays/staging" ;;
    prod | production) echo "$REPO_ROOT/gitops/apps/checkout/overlays/prod" ;;
    *) echo "unknown environment: $1 (staging|prod)" >&2; return 2 ;;
  esac
}

short_env() {
  case "$1" in
    production) echo prod ;;
    *) echo "$1" ;;
  esac
}

current_digest() {
  yq '.images[] | select(.name == "checkout") | .digest' "$(overlay_dir "$1")/kustomization.yaml"
}

set_digest() { # env digest
  local file
  file="$(overlay_dir "$1")/kustomization.yaml"
  DIGEST="$2" yq -i '(.images[] | select(.name == "checkout") | .digest) = strenv(DIGEST)' "$file"
}

bot_identity() {
  # Commits made by CI are attributed to the Actions bot; humans use their own identity.
  if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then
    git config user.name "github-actions[bot]"
    git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
  fi
}

push_with_retry() {
  # Other promotions may land on main meanwhile; rebase our single commit and retry.
  local attempt
  for attempt in 1 2 3 4 5; do
    if git push origin HEAD:main; then return 0; fi
    echo "push rejected (attempt $attempt), rebasing on origin/main" >&2
    git pull --rebase origin main
    sleep $((attempt * 2))
  done
  echo "could not push after 5 attempts" >&2
  return 1
}
