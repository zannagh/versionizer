#!/usr/bin/env bash
# End-to-end test of build-reuse/restore.sh against a stubbed GitHub API
# (build-reuse-harness.sh). Needs zip, unzip and jq.
# Usage: tests/test-build-reuse-restore.sh [WORKDIR]
set -uo pipefail

# shellcheck source=tests/build-reuse-harness.sh
. "$(dirname "${BASH_SOURCE[0]}")/build-reuse-harness.sh"

new_stub verdict
restore x
want "S3: lint run skipped, older pr run wins (verdict only)" hit true
want "S3: run id of the pr run" run-id 200
want "version output" version 1.1.0
want "matched-version on a hit" matched-version 1.1.0

new_stub files; dest="$work/files-dest"
restore x "$dest"
want "files: hit" hit true
[ "$(cat "$dest/dist/app.txt" 2>/dev/null)" = built ] && ok "files: output restored" || bad "files" "missing"

new_stub fallback; dest="$work/fallback-dest"
printf '{"artifacts":[%s,%s]}' "$(artifact 12 202 2026-12-03T00:00:00Z)" "$(artifact 10 200 2026-12-01T00:00:00Z)" > "$STUB/list-$key.json"
run_json .github/workflows/pr.yml > "$STUB/run-202.json"
marker_zip "$STUB/zip-12.zip" "{\"tree\":\"$tree\",\"version\":\"1.1.0\"}"
restore x "$dest"
want "S3: newest has no files, next candidate is tried" run-id 200
want "S3: fallback hit" hit true

new_stub nofiles; dest="$work/nofiles-dest"
printf '{"artifacts":[]}' > "$STUB/list-$key-files.json"
restore x "$dest"
want "no files anywhere: miss" hit false
[ ! -e "$dest" ] && ok "no partial output on a miss" || bad "partial output" "$dest exists"

new_stub mismatch
marker_zip "$STUB/zip-10.zip" "{\"tree\":\"$tree\",\"version\":\"1.2.0\"}"
restore x
want "version mismatch: miss" hit false
want "version mismatch: tests still passed" tests-passed true
want "no matched-version on a miss" matched-version ""

new_stub caller
marker_zip "$STUB/zip-10.zip" "{\"tree\":\"$tree\",\"version\":\"2.0.0-beta.3\"}"
CALLER_VERSION=2.0.0-beta.3 restore x "$work/caller-dest"
want "caller version: hit" hit true
want "caller version: version output is the caller's" version 2.0.0-beta.3
want "caller version: matched-version" matched-version 2.0.0-beta.3
CALLER_VERSION=2.0.0-beta.4 restore x "$work/caller-miss-dest"
want "caller version differs: miss" hit false
new_stub callerbot # the release bot would match (1.1.0), the caller's version does not
CALLER_VERSION=3.0.0 restore x
want "caller version replaces the calculator: miss" hit false
CALLER_VERSION=$'1.1.0\nhit=true' restore x
want "multi-line caller version: miss" hit false

# head_case NAME HEAD_SHA REASON: the only pr.yml run has HEAD_SHA.
head_case() {
  new_stub "$1"; run_json .github/workflows/pr.yml "$2" > "$STUB/run-200.json"
  stub_pulls pulls-default.json pulls.json "$2" # its pull request has that head
  restore x
  want "forged ($1): miss" hit false
  [[ "$log" == *"Rejected run 200: "*"$3"* ]] && ok "forged ($1): notice" || bad "forged ($1) notice" "$log"
}
head_case other-code "$other_head" "does not give the tree"
head_case conflict "$conflict_head" "does not merge cleanly"
head_case unfetchable 0123456789012345678901234567890123456789 "cannot fetch"
head_case no-sha "" "head commit, head branch or default branch unknown"

new_stub forged-first; dest="$work/forged-dest"
printf '{"artifacts":[%s,%s]}' "$(artifact 12 202 2026-12-03T00:00:00Z)" "$(artifact 10 200 2026-12-01T00:00:00Z)" > "$STUB/list-$key.json"
run_json .github/workflows/pr.yml "$other_head" > "$STUB/run-202.json"
stub_pulls pulls-default.json forged.json "$other_head" # both heads have a pull request
jq -s add "$STUB/pulls.json" "$STUB/forged.json" > "$STUB/both.json"; mv "$STUB/both.json" "$STUB/pulls.json"
marker_zip "$STUB/zip-12.zip" "{\"tree\":\"$tree\",\"version\":\"1.1.0\"}"
restore x "$dest"
want "forged newest: next candidate wins" run-id 200
[[ "$log" == *"Rejected run 202: "*"does not give the tree"* ]] && ok "forged newest: rejected by the head check" || bad "forged newest notice" "$log"

new_stub pushed
run_json .github/workflows/pr.yml "$squash" push main > "$STUB/run-200.json"
EVENTS=pull_request,push restore x
want "push marker with the same tree: hit" hit true
run_json .github/workflows/pr.yml "$other_head" push main > "$STUB/run-200.json"
EVENTS=pull_request,push restore x
want "push marker head_sha mismatch: miss" hit false
[[ "$log" == *"different tree"* ]] && ok "push mismatch: notice" || bad "push notice" "$log"

new_stub noversion
marker_zip "$STUB/zip-10.zip" "{\"tree\":\"$tree\"}"
restore x "$work/noversion-dest"
want "B1: marker without version and path set: miss" hit false
want "verdict-only marker, path set: tests passed" tests-passed true
restore x
want "B1: marker without version, verdict only: hit" hit true

new_stub emptyver
marker_zip "$STUB/zip-10.zip" "{\"tree\":\"$tree\",\"version\":\"\"}"
restore x
want "B1: marker with empty version vs 1.1.0: miss" hit false

# base_case NAME REASON: after changing the stubbed pull requests, restore misses.
base_case() {
  restore x
  want "base ($1): miss" hit false
  want "base ($1): tests not skipped" tests-passed false
  [[ "$log" == *"Rejected run 200: "*"$2"* ]] && ok "base ($1): notice" || bad "base ($1) notice" "$log"
}
new_stub base-other; stub_pulls pulls-other-base.json
base_case other "#8 into evil"
new_stub base-mixed; stub_pulls pulls-mixed.json
base_case mixed "#8 into evil"
new_stub base-none; cp "$fx/pulls-empty.json" "$STUB/pulls.json"
base_case none "no pull request"
new_stub base-api; echo '{"message":"Not Found"}' > "$STUB/pulls.json"
base_case api-error "Not Found"
[[ "$log" != *"::warning"* ]] && ok "base: no permission warning for other errors" || bad "warning" "$log"
new_stub base-403; touch "$STUB/pulls.json.403"
base_case forbidden "pull-requests: read"
[[ "$log" == *"::warning title=build-reuse::"*"pull-requests: read"* ]] && ok "403: warns, names the permission" || bad "403 warning" "$log"
new_stub base-403-events; touch "$STUB/events-7.json.403"
base_case forbidden-events "pull-requests: read"
[[ "$log" == *"::warning"* ]] && ok "403 on events: warns" || bad "403 events warning" "$log"
new_stub base-moved; echo '[{"event":"base_ref_changed"}]' > "$STUB/events-7.json"
base_case retargeted "was changed"
moved='[{"event":"base_ref_changed","created_at":"2026-12-01T10:00:00Z"}]'
# run_times CREATED [STARTED]: set the times of run 200.
run_times() {
  jq --arg c "$1" --arg s "${2:-$1}" '. + {created_at: $c, run_started_at: $s}' "$STUB/run-200.json" > "$STUB/run.tmp" \
    && mv "$STUB/run.tmp" "$STUB/run-200.json"
}
new_stub moved-before-run; echo "$moved" > "$STUB/events-7.json"; run_times 2026-12-01T10:08:28Z
restore x
want "base changed before the run: hit" hit true
new_stub moved-after-run; echo "$moved" > "$STUB/events-7.json"; run_times 2026-12-01T09:00:00Z
base_case moved-after-run "was changed"
new_stub moved-rerun; echo "$moved" > "$STUB/events-7.json"; run_times 2026-12-01T09:00:00Z 2026-12-01T11:00:00Z
base_case moved-before-rerun "was changed" # a re-run keeps the old base
new_stub branch-side; stub_pulls pulls-mixed.json branch-pulls.json # commit list is clean
base_case side-branch "#8 into evil"
new_stub branch-moved # a closed PR of the branch that was retargeted to main
printf '[{"number":9,"base":{"ref":"main"}}]' > "$STUB/branch-pulls.json"
echo '[{"event":"base_ref_changed"}]' > "$STUB/events-9.json"
base_case branch-retargeted "#9: its base branch was changed"
new_stub branch-api; echo '{"message":"Not Found"}' > "$STUB/branch-pulls.json"
base_case branch-api-error "Not Found"
new_stub branch-403; touch "$STUB/branch-pulls.json.403"
base_case branch-forbidden "pull-requests: read"
new_stub branch-none; cp "$fx/pulls-empty.json" "$STUB/branch-pulls.json"
restore x
want "branch: no PR under that name still hits via the commit" hit true
new_stub base-ok
restore x
want "base: default branch PR hits" hit true
want "base: hit means tests passed" tests-passed true
new_stub stacked # #414 is stacked on #413's branch, so it contains the commit
stub_pulls pulls-stacked.json
echo '[{"event":"merged"}]' > "$STUB/events-413.json"
echo '[{"event":"base_ref_changed"}]' > "$STUB/events-414.json"
restore x
want "stacked PR on top: hit" hit true
! grep -q '/issues/414/events' "$STUB/requests" && ok "stacked PR: its events are not looked up" || bad "stacked events" "$(cat "$STUB/requests")"
new_stub side-same-head; stub_pulls pulls-side-branch.json # branch lookup is clean
echo '[{"event":"merged"}]' > "$STUB/events-413.json"
base_case side-same-head "#415 into evil"
new_stub contains-only; stub_pulls pulls-contains-only.json
base_case contains-only "no pull request"
new_stub fork-same-head; stub_pulls pulls-fork.json
restore x
want "fork PR with the same head: ignored" hit true
new_stub fork-only; stub_pulls pulls-fork-only.json
base_case fork-only "no pull request"
new_stub othertree; marker_zip "$STUB/zip-10.zip" '{"tree":"0000","version":"1.1.0"}'
restore x
want "other tree in marker: tests not skipped" tests-passed false
grep -q "/commits/$pr_head/pulls" "$STUB/requests" && ok "base: looks up the PRs of the head commit" || bad "base query" "$(cat "$STUB/requests")"
grep -q 'head=zannagh:feat/x .*state=all' "$STUB/requests" && ok "base: and all PRs of the head branch" || bad "branch query" "$(cat "$STUB/requests")"

new_stub noid
echo '{}' > "$STUB/repo.json"
restore x
want "nit: missing repo id is a miss" hit false
[[ "$log" == *"repository lookup failed"* ]] && ok "nit: reported as lookup failure, not fork" || bad "repo id notice" "$log"

new_stub noworkflow
restore x "" ""
want "S3: workflow input required" hit false

new_stub injection
printf '{"message":"bad\\n::set-output name=hit::true"}' > "$STUB/list-$key.json"
restore x
[ "$(printf '%s\n' "$log" | grep -c '^::')" = 1 ] && ok "nit: notice text has no injected command" || bad "notice injection" "$log"
want "API error: miss" hit false

echo "passed=$pass failed=$fail"
[ "$fail" = 0 ]
