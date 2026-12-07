#!/usr/bin/env bash
# The save job check of build-reuse: restore.sh, find-job.sh and the marker
# against a stubbed GitHub API (build-reuse-harness.sh).
# Usage: tests/test-build-reuse-job.sh [WORKDIR]
set -uo pipefail

# shellcheck source=tests/build-reuse-harness.sh
. "$(dirname "${BASH_SOURCE[0]}")/build-reuse-harness.sh"

job() { # id name status conclusion [runner]
  local c=null; [ -z "$4" ] || c="\"$4\""
  printf '{"id":%s,"name":"%s","status":"%s","conclusion":%s,"runner_name":"%s"}' "$1" "$2" "$3" "$c" "${5:-r}"
}
jobs_json() { local IFS=,; printf '{"jobs":[%s]}' "$*"; }
run_state() { # conclusion (empty = in progress)
  local c=null; [ -z "$1" ] || c="\"$1\""
  run_json .github/workflows/pr.yml | jq -c --argjson c "$c" '.conclusion = $c' > "$STUB/run-200.json"
}
# case_stub NAME RUN_CONCLUSION [MARKER_EXTRA]: run 200 whose marker names job 5.
case_stub() {
  new_stub "$1"; run_state "$2"
  local extra="${3-,\"job\":\"save\",\"job_id\":5,\"job_name\":\"Save build\"}"
  marker_zip "$STUB/zip-10.zip" "{\"tree\":\"$tree\",\"version\":\"1.1.0\"$extra}"
}
said() { # name text
  [[ "$log" == *"$2"* ]] && ok "$1" || bad "$1" "$log"
}
slow="$(job 6 slow in_progress "")"
saved="$(job 5 "Save build" completed success)"

case_stub running ""; jobs_json "$slow" "$saved" > "$STUB/jobs-200.json"
restore x
want "run in progress, save job succeeded: hit" hit true
grep -q 'filter=latest.*/actions/runs/200/jobs' "$STUB/requests" && ok "asks for the latest jobs" || bad "jobs query" "$(cat "$STUB/requests")"

case_stub other-failed failure; jobs_json "$(job 6 slow completed failure)" "$saved" > "$STUB/jobs-200.json"
restore x
want "run failed in another job: hit" hit true

# miss_case NAME RUN_CONCLUSION REASON JOB...
miss_case() {
  case_stub "$1" "$2"; jobs_json "${@:4}" > "$STUB/jobs-200.json"
  restore x
  want "$1: miss" hit false
  want "$1: tests not skipped" tests-passed false
  said "$1: reason" "$3"
}
miss_case save-failed failure "did not succeed (failure)" "$(job 5 "Save build" completed failure)"
miss_case save-running "" "did not succeed (in_progress)" "$(job 5 "Save build" in_progress "")"
miss_case save-skipped success "did not succeed (skipped)" "$(job 5 "Save build" completed skipped)"
miss_case save-missing success "not found in the run" "$slow"
miss_case name-is-exact "" "not found in the run" "$(job 9 "Save build (linux)" completed success)" \
  "$(job 8 "ci / Save build" completed success)" "$(job 7 save completed success)"
miss_case rerun-failed "" "did not succeed (failure)" "$(job 50 "Save build" completed failure)"
miss_case id-beats-name "" "did not succeed (failure)" "$(job 5 renamed completed failure)" "$(job 7 "Save build" completed success)"

case_stub rerun failure; jobs_json "$(job 50 "Save build" completed success)" > "$STUB/jobs-200.json"
restore x
want "new id after a re-run, same name: hit" hit true

case_stub key-only "" ',"job":"save"'; jobs_json "$(job 7 save completed success)" > "$STUB/jobs-200.json"
restore x
want "marker with the job key only: matches that name" hit true

case_stub paged ""
page=(); for i in $(seq 100 199); do page+=("$(job "$i" "t$i" completed success)"); done
jobs_json "${page[@]}" > "$STUB/jobs-200.json"; jobs_json "$saved" > "$STUB/jobs-200.json.p2"
restore x
want "save job on the second page: hit" hit true
case_stub paged-broken ""
jobs_json "${page[@]}" > "$STUB/jobs-200.json"
restore x
want "second page fails: miss" hit false

case_stub old-ok success ""
restore x
want "old marker, run succeeded: hit" hit true
case_stub old-running "" ""; jobs_json "$saved" > "$STUB/jobs-200.json"
restore x
want "old marker, run in progress: miss" hit false
said "old marker: reason" "run did not succeed (conclusion: none)"

case_stub jobs-error success
restore x
want "jobs lookup fails: miss" hit false
said "jobs lookup fails: notice" "::notice title=build-reuse::No build reused: job lookup for run 200 failed"
case_stub jobs-garbage success; echo '{"message":"Not Found"}' > "$STUB/jobs-200.json"
restore x
want "unexpected jobs response: miss" hit false
case_stub jobs-403 success; touch "$STUB/jobs-200.json.403"
restore x
want "jobs 403: miss" hit false
said "jobs 403: warns, names the permission" "::warning title=build-reuse::The job lookup was refused (HTTP 403). Add 'actions: read'"

# find_job CHECK_RUN_ID: find-job.sh on runner me, sets $log and $outputs
find_job() {
  local o="$work/find-$RANDOM"; : > "$o"
  log="$(PATH="$work/bin:$PATH" API=https://api.test REPO=zannagh/demo GH_TOKEN=dummy GITHUB_OUTPUT="$o" \
    GITHUB_RUN_ID=300 GITHUB_RUN_ATTEMPT=2 RUNNER_NAME=me CHECK_RUN_ID="$1" "$root/build-reuse/find-job.sh" 2>&1)"
  outputs="$(cat "$o")"
}
new_stub find
jobs_json "$(job 1 other in_progress "" you)" "$(job 2 finished completed success me)" \
  "$(job 3 "ci / save (linux)" in_progress "" me)" > "$STUB/jobs-300.json"
find_job ""
want "find: by runner, job in progress" job-id 3
want "find: display name" job-name "ci / save (linux)"
grep -q '/actions/runs/300/attempts/2/jobs' "$STUB/requests" && ok "find: this attempt" || bad "find url" "$(cat "$STUB/requests")"
find_job 1
want "find: check run id wins over the runner" job-name other
jobs_json "$(job 3 a in_progress "" me)" "$(job 4 b in_progress "" me)" > "$STUB/jobs-300.json"
find_job ""
want "find: ambiguous runner, no id" job-id ""
new_stub find-403; touch "$STUB/jobs-300.json.403"
find_job 77
want "find: lookup refused, id kept" job-id 77
want "find: lookup refused, no name" job-name ""
said "find: names the permission" "actions: read"

m="$work/job-marker.json"
GITHUB_JOB=save JOB_ID=5 JOB_NAME="Save build" "$root/build-reuse/write-marker.sh" "$m"
[ "$(jq -c '[.job,.job_id,.job_name]' "$m")" = '["save",5,"Save build"]' ] && ok "marker records the job" || bad "marker job" "$(cat "$m")"
GITHUB_JOB="" "$root/build-reuse/write-marker.sh" "$m"
[ "$(jq 'has("job")' "$m")" = false ] && ok "no GITHUB_JOB, no job" || bad "marker job" "$(cat "$m")"

echo "passed=$pass failed=$fail"
[ "$fail" = 0 ]
