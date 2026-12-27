#!/usr/bin/env bash
# Implements build-reuse/restore. Never fails; writes outputs to $GITHUB_OUTPUT.
# Env: NAME EVENTS WORKFLOW WANT_PATH PREFIX DEFAULT_BRANCH REPO API GH_TOKEN
#      GITHUB_OUTPUT RUNNER_TEMP, optional CALLER_VERSION (the version the caller
#      builds HEAD with; replaces the release bot calculation) and DELETE_AFTER
#      ('true', the default, deletes the reused artifacts after a hit)
# Run in the checked out repository (full history and tags). Needs curl, jq, unzip.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
sel="$here/select-artifact.sh"
# shellcheck source=build-reuse/cleanup-lib.sh
. "$here/cleanup-lib.sh"
# shellcheck source=build-reuse/job-lib.sh
. "$here/job-lib.sh"
last="no usable run"
matched=""
used_files=""
passed="false"
warned=""
jobs_warned=""
errors="$(mktemp)"

annotate() { echo "::notice title=build-reuse::$(printf '%s' "$1" | tr '\r\n' '  ')"; }
notice() { annotate "No build reused: $1"; }
miss() { notice "$1"; printf 'hit=false\nrun-id=\ntests-passed=%s\n' "$passed" >> "$GITHUB_OUTPUT"; exit 0; }
api() { curl -fsS -H "Authorization: Bearer $GH_TOKEN" -H "Accept: application/vnd.github+json" "$@"; }

list() { # artifact name -> JSON listing
  api -G --data-urlencode "name=$1" --data-urlencode per_page=30 "$API/repos/$REPO/actions/artifacts"
}

# fetch_zip ARTIFACT_ID DEST: download and unpack; DEST only appears when complete.
fetch_zip() {
  local tmp zip
  tmp="$(mktemp -d)"; zip="$tmp/a.zip"
  api -L -o "$zip" "$API/repos/$REPO/actions/artifacts/$1/zip" || return 1
  unzip -q -o "$zip" -d "$tmp/x" || return 1
  mkdir -p "$2" && cp -R "$tmp/x/." "$2/"
}

# lookup_failed WHAT: sets $last; a 403 (stderr of curl in $errors) also warns once.
lookup_failed() {
  last="$1 failed"
  grep -q 'error: 403' "$errors" || return 0
  last="$1 was refused (403): the restore job needs 'pull-requests: read'"
  [ -n "$warned" ] || echo "::warning title=build-reuse::The $1 was refused (HTTP 403). Add 'pull-requests: read' to the permissions of the restore job (or the API rate limit is used up). No pull request build can be reused until then."
  warned=1
}

# check_retarget PR_NUMBER RUN_CREATED_AT: no base change in its events that the run
# may not have seen (at most 5 pages).
check_retarget() {
  local page events count
  for page in 1 2 3 4 5; do
    events="$(api -G --data-urlencode per_page=100 --data-urlencode "page=$page" "$API/repos/$REPO/issues/$1/events" 2>"$errors")" \
      || { lookup_failed "event lookup for pull request #$1"; return 1; }
    count="$(printf '%s' "$events" | "$sel" check-events "$2" 2>&1)" || { last="pull request #$1: $count"; return 1; }
    [ "$count" -ge 100 ] || return 0
  done
  last="pull request #$1 has too many events to check"; return 1
}

# check_base HEAD_SHA BRANCH RUN_CREATED_AT: the pull requests with that commit as
# their head, and all from that branch (closed ones too), target the default
# branch and did so before the run was created.
check_base() {
  local pulls numbers named n
  [[ "$1" =~ ^[0-9a-f]+$ ]] && [ -n "$2" ] && [ -n "$DEFAULT_BRANCH" ] \
    || { last="head commit, head branch or default branch unknown"; return 1; }
  pulls="$(api -G --data-urlencode per_page=100 "$API/repos/$REPO/commits/$1/pulls" 2>"$errors")" \
    || { lookup_failed "pull request lookup"; return 1; }
  numbers="$(printf '%s' "$pulls" | "$sel" check-pulls "$DEFAULT_BRANCH" --head "$1" "$REPO" 2>&1)" || { last="$numbers"; return 1; }
  pulls="$(api -G --data-urlencode "head=${REPO%%/*}:$2" --data-urlencode state=all --data-urlencode per_page=100 \
    "$API/repos/$REPO/pulls" 2>"$errors")" || { lookup_failed "pull request lookup"; return 1; }
  named="$(printf '%s' "$pulls" | "$sel" check-pulls "$DEFAULT_BRANCH" --allow-empty 2>&1)" || { last="$named"; return 1; }
  for n in $(printf '%s\n' $numbers $named | sort -un); do check_retarget "$n" "$3" || return 1; done
}

# check_origin RUN_ID RUN_JSON: where the run came from. Pull request runs need
# the default branch as base; every run's head commit must lead to HEAD's tree.
check_origin() {
  local event sha branch created
  event="$(printf '%s' "$2" | jq -r '.event // ""')"
  sha="$(printf '%s' "$2" | jq -r '.head_sha // ""')"
  branch="$(printf '%s' "$2" | jq -r '.head_branch // ""')"
  # Not run_started_at: a re-run moves that, but keeps the base of the first attempt.
  created="$(printf '%s' "$2" | jq -r '.created_at // ""')"
  if [[ "$event" != pull_request* ]] || check_base "$sha" "$branch" "$created"; then
    last="$("$here/check-head.sh" "$event" "$sha" 2>&1)" && return 0
  fi
  annotate "Rejected run $1: $last"
  return 1
}

# check_verdict RUN_ID RUN_JSON MARKER_FILE: the job that saved the marker
# succeeded, whatever the rest of the run does. A marker without a job (saved by
# v3.1) needs the whole run to have succeeded. Sets $last on failure.
check_verdict() {
  local job id name jobs
  job="$(jq -r '.job // ""' "$3" 2>/dev/null)"
  if [ -z "$job" ]; then
    last="$(printf '%s' "$2" | "$sel" check-conclusion 2>&1)"
    return
  fi
  id="$(jq -r '.job_id // ""' "$3")"
  name="$(jq -r '.job_name // .job' "$3")"
  jobs="$(list_jobs "$API/repos/$REPO/actions/runs/$1/jobs" "$errors")" || { jobs_failed "$1"; return 1; }
  last="$(printf '%s' "$jobs" | "$sel" check-job "$id" "$name" 2>&1)"
}

# jobs_failed RUN_ID: sets $last; a 403 also warns once.
jobs_failed() {
  last="job lookup for run $1 failed"
  grep -q 'error: 403' "$errors" || return 0
  last="job lookup for run $1 was refused (403): the restore job needs 'actions: read'"
  [ -n "$jobs_warned" ] || echo "::warning title=build-reuse::The job lookup was refused (HTTP 403). Add 'actions: read' to the permissions of the restore job (or the API rate limit is used up)."
  jobs_warned=1
}

# try_candidate RUN_ID ARTIFACT_ID: sets $last on failure, $matched on success
# and $passed once a trusted run has a marker for this tree.
try_candidate() {
  local run_id="$1" art_id="$2" run dir files_id
  run="$(api "$API/repos/$REPO/actions/runs/$run_id")" || { last="run lookup failed"; return 1; }
  last="$(printf '%s' "$run" | "$sel" check-run "$REPO" --events "$EVENTS" --workflow "$WORKFLOW" --default-branch "$DEFAULT_BRANCH" --any-conclusion 2>&1)" || return 1
  check_origin "$run_id" "$run" || return 1
  dir="$(mktemp -d)/marker"
  fetch_zip "$art_id" "$dir" || { last="marker download failed"; return 1; }
  last="$("$sel" check-tree "$tree" < "$dir/build-reuse.json" 2>&1)" || return 1
  check_verdict "$run_id" "$run" "$dir/build-reuse.json" || return 1
  passed="true" # this tree was green, whatever version it was built with
  last="$("$sel" check-marker "$tree" "$version" < "$dir/build-reuse.json" 2>&1)" || return 1
  if [ -n "$WANT_PATH" ]; then
    last="$("$sel" check-marker "$tree" "$version" --require-version < "$dir/build-reuse.json" 2>&1)" || return 1
  fi
  matched="$(jq -r '.version // ""' < "$dir/build-reuse.json")"
  [ -n "$WANT_PATH" ] || return 0
  files_id="$(list "$key-files" | "$sel" files-artifact "$run_id" 2>&1)" || { last="$files_id"; return 1; }
  fetch_zip "$files_id" "$WANT_PATH" || { last="output download failed"; return 1; }
  used_files="$files_id"
}

# discard_used RUN_ID MARKER_ID: delete the reused marker and its output.
discard_used() {
  local listing
  if [ -z "$used_files" ]; then # verdict only: there may be output we did not fetch
    if listing="$(list "$key-files" 2>"$errors")"; then
      used_files="$(printf '%s' "$listing" | "$sel" files-artifact "$1" 2>/dev/null)" || used_files=""
    else
      cleanup_failed "Looking up $key-files" "$errors"
    fi
  fi
  # shellcheck disable=SC2086
  delete_artifacts $used_files "$2"
}

[ -n "$WORKFLOW" ] || miss "input workflow is required (the PR workflow file that runs build-reuse/save)"
version="${CALLER_VERSION:-}"
case "$version" in *$'\n'* | *$'\r'*) miss "input version must be a single line" ;; esac
if [ -z "$version" ]; then
  version="$("$here/head-version.sh" "$PREFIX" "$DEFAULT_BRANCH" 2>/dev/null)" || version=""
fi
echo "version=$version" >> "$GITHUB_OUTPUT"
key="$("$here/tree-key.sh" "$NAME")" || miss "cannot compute the tree of HEAD (is the repository checked out?)"
echo "key=$key" >> "$GITHUB_OUTPUT"
tree="$(git rev-parse 'HEAD^{tree}')"

artifacts="$(list "$key")" || miss "artifact lookup failed"
repo_id="$(api "$API/repos/$REPO" | jq -r '.id // empty')" || repo_id=""
[ -n "$repo_id" ] || miss "repository lookup failed"
cands="$(printf '%s' "$artifacts" | "$sel" candidates "$repo_id" 2>&1)" || miss "$cands ($key)"

while read -r run_id art_id; do
  if try_candidate "$run_id" "$art_id"; then
    echo "Found $key in run $run_id"
    echo "hit=true" >> "$GITHUB_OUTPUT"
    echo "run-id=$run_id" >> "$GITHUB_OUTPUT"
    echo "matched-version=$matched" >> "$GITHUB_OUTPUT"
    echo "tests-passed=true" >> "$GITHUB_OUTPUT"
    [ "${DELETE_AFTER-true}" != true ] || discard_used "$run_id" "$art_id"
    exit 0
  fi
done <<< "$cands"
miss "$last ($key)"
