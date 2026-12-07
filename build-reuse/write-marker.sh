#!/usr/bin/env bash
# Writes the verdict marker for build-reuse/save.
# Usage: write-marker.sh OUTFILE [NEEDS_JSON] [VERSION]   (run in the checked out repo)
# Env: GITHUB_RUN_ID, GITHUB_RUN_ATTEMPT, GITHUB_SHA, GITHUB_JOB, JOB_ID,
# JOB_NAME (all optional). The JOB values (find-job.sh) name the saving job,
# whose success restore requires; without GITHUB_JOB none is recorded.
# VERSION is the version main is expected to get. Without one the marker has
# no version key (verdict only).
# NEEDS_JSON is toJSON(needs) of the save job; the jobs that passed are listed.
set -euo pipefail
out="$1"; needs="${2:-}"; version="${3:-}"
[ -n "$needs" ] || needs='{}'
tree="$(git rev-parse 'HEAD^{tree}')"
mkdir -p "$(dirname "$out")"
printf '%s' "$needs" | jq --arg version "$version" --arg tree "$tree" \
  --arg run "${GITHUB_RUN_ID:-}" --arg attempt "${GITHUB_RUN_ATTEMPT:-}" --arg sha "${GITHUB_SHA:-}" \
  --arg job "${GITHUB_JOB:-}" --arg job_id "${JOB_ID:-}" --arg job_name "${JOB_NAME:-}" '
  {tree: $tree, run_id: $run, run_attempt: $attempt, commit: $sha,
   passed_jobs: [to_entries[] | select(.value.result == "success") | .key] | sort}
  + (if $version == "" then {} else {version: $version} end)
  + (if $job == "" then {} else
       {job: $job}
       + (if $job_id == "" then {} else {job_id: ($job_id | tonumber)} end)
       + (if $job_name == "" then {} else {job_name: $job_name} end) end)' > "$out"
