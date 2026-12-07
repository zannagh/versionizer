#!/usr/bin/env bash
# For build-reuse/save on pull_request: deletes the marker and output artifacts
# that earlier runs of this workflow saved for this pull request, whatever their
# tree. "This pull request" = same head repository and head branch, run created
# after the pull request was opened. Never fails.
# Env: NAME HEAD_BRANCH HEAD_REPO_ID PR_CREATED RUN_ID REPO API GH_TOKEN
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=build-reuse/cleanup-lib.sh
. "$here/cleanup-lib.sh"
errors="$(mktemp)"

skip() { echo "::notice title=build-reuse::$(cleanup_line "Earlier artifacts not cleaned up: $1")"; exit 0; }
lookup() { # [curl options] URL: sets $response or gives up
  response="$(cleanup_api -G --data-urlencode per_page=100 "$@" 2>"$errors")" \
    || { cleanup_failed "Looking up earlier artifacts" "$errors"; exit 0; }
}

[[ "${HEAD_REPO_ID:-}" =~ ^[0-9]+$ ]] && [ -n "${HEAD_BRANCH:-}" ] && [ -n "${PR_CREATED:-}" ] \
  || skip "head branch, head repository or creation time of the pull request unknown"

lookup "$API/repos/$REPO/actions/runs/$RUN_ID"
read -r workflow number <<< "$(printf '%s' "$response" | jq -r '"\(.workflow_id) \(.run_number)"' 2>/dev/null)"
[[ "${workflow:-}" =~ ^[0-9]+$ && "${number:-}" =~ ^[0-9]+$ ]] || skip "unexpected response for this run"

# Lower run numbers only: a re-run of an old run must not delete newer builds.
lookup --data-urlencode "branch=$HEAD_BRANCH" --data-urlencode event=pull_request \
  "$API/repos/$REPO/actions/workflows/$workflow/runs"
runs="$(printf '%s' "$response" | jq -r --arg branch "$HEAD_BRANCH" --arg since "$PR_CREATED" \
  --argjson repo "$HEAD_REPO_ID" --argjson number "$number" '
  .workflow_runs[]
  | select(.head_branch == $branch and .head_repository.id == $repo
           and .run_number < $number and .created_at >= $since)
  | .id' 2>/dev/null)" || skip "unexpected response for the workflow runs"

for run in $runs; do
  lookup "$API/repos/$REPO/actions/runs/$run/artifacts"
  # Exactly <name>-<tree>[-files], so name 'build' leaves 'build-linux-...' alone.
  ids="$(printf '%s' "$response" | jq -r --arg prefix "${NAME:-build}-" '
    .artifacts[]
    | select(.expired == false and (.name | startswith($prefix)))
    | select(.name[($prefix | length):] | test("^([0-9a-f]{40}|[0-9a-f]{64})(-files)?$"))
    | .id' 2>/dev/null)" || skip "unexpected response for the artifacts of run $run"
  # shellcheck disable=SC2086
  delete_artifacts $ids
done
