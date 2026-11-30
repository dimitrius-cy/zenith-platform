#!/usr/bin/env bash
# One-command rollback: put the last known-good image digest back in Git.
#
#   scripts/rollback.sh <staging|prod>                    revert the latest promotion of <env>
#   scripts/rollback.sh <staging|prod> --commit <sha>     revert this promotion commit (CI uses this)
#   scripts/rollback.sh <staging|prod> --to <sha256:...>  pin an explicit digest (rolling back further)
#   add --push to push to main (CI); otherwise review the commit and `git push` yourself.
#
# Why a Git revert and not `kubectl argo rollouts undo`: Argo CD self-heals to
# Git, so a cluster-only undo would be reverted to the bad digest within a
# minute. The revert makes Git (the desired state) the last known-good version
# again; Argo CD syncs it, and Argo Rollouts switches back to the stable
# ReplicaSet without a new canary, because that ReplicaSet already exists.
#
# Last known-good = the digest before the reverted promotion. It is known-good
# because every promotion either passed its health gate or was reverted.
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

env="$(short_env "${1:?usage: rollback.sh <staging|prod> [--commit sha | --to digest] [--push]}")"
shift
commit="" to="" push=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --commit) commit="$2"; shift 2 ;;
    --to) to="$2"; shift 2 ;;
    --push) push=1; shift ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

overlay="$(overlay_dir "$env")/kustomization.yaml"
before="$(current_digest "$env")"
bot_identity

if [[ -n "$to" ]]; then
  [[ "$to" =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "not a digest: $to" >&2; exit 2; }
  set_digest "$env" "$to"
  git add "$overlay"
  git commit -q -m "rollback($env): pin checkout to $to" -m "was: $before"
else
  if [[ -z "$commit" ]]; then
    commit="$(git log --format=%H --grep="^deploy($env):" -n 1 -- "$overlay")"
    [[ -n "$commit" ]] || { echo "no deploy($env) commit found" >&2; exit 1; }
    if [[ -n "$(git log --format=%H -n 1 --grep="This reverts commit $commit")" ]]; then
      echo "the latest promotion ($commit) is already reverted; use --to <digest> to go further back" >&2
      exit 1
    fi
  fi
  git revert --no-edit "$commit"
fi

after="$(current_digest "$env")"
echo "rollback($env): $before -> $after"
if [[ -n "$push" ]]; then
  push_with_retry
else
  echo "Review with 'git show', then 'git push origin HEAD:main'. Argo CD syncs within ~1 minute."
fi
