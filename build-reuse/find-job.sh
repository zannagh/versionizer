#!/usr/bin/env bash
# For build-reuse/save: writes job-id and job-name (the name the jobs API shows,
# which differs from GITHUB_JOB for 'name:', matrix and reusable workflow jobs)
# of the running job to $GITHUB_OUTPUT. Never fails; unknown values stay empty.
# The job is CHECK_RUN_ID (job.check_run_id) or, where the runner does not give
# that, the only job of this attempt in progress on RUNNER_NAME.
# Env: CHECK_RUN_ID RUNNER_NAME GITHUB_RUN_ID GITHUB_RUN_ATTEMPT REPO API
#      GH_TOKEN GITHUB_OUTPUT
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=build-reuse/cleanup-lib.sh
. "$here/cleanup-lib.sh"
# shellcheck source=build-reuse/job-lib.sh
. "$here/job-lib.sh"
errors="$(mktemp)"

id="${CHECK_RUN_ID:-}"
[[ "$id" =~ ^[0-9]+$ ]] || id=""
name=""
url="$API/repos/$REPO/actions/runs/${GITHUB_RUN_ID:-}/attempts/${GITHUB_RUN_ATTEMPT:-1}/jobs"
if jobs="$(list_jobs "$url" "$errors")"; then
  found="$(printf '%s' "$jobs" | jq -c --arg id "$id" --arg runner "${RUNNER_NAME:-}" '
    [.[] | select(if $id != "" then (.id | tostring) == $id
                  else $runner != "" and .runner_name == $runner and .status == "in_progress" end)]
    | if length == 1 then .[0] else empty end' 2>/dev/null)"
  if [ -n "$found" ]; then
    id="$(printf '%s' "$found" | jq -r '.id')"
    name="$(printf '%s' "$found" | jq -r '.name // "" | gsub("[\r\n]"; " ")')"
  fi
fi
if [ -z "$name" ]; then
  hint=""
  grep -q 'error: 403' "$errors" && hint=" Add 'actions: read' to the permissions of this job."
  echo "::notice title=build-reuse::Could not look up the name of this job.$hint If it has its own name, a matrix or a calling workflow, restore may not find it and then misses."
fi
printf 'job-id=%s\njob-name=%s\n' "$id" "$name" >> "$GITHUB_OUTPUT"
