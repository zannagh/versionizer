#!/usr/bin/env bash
# End-to-end test of build-reuse/restore.sh against a stubbed GitHub API: a fake
# `curl` on PATH serves recorded JSON and zip files. Needs zip, unzip and jq.
# Usage: tests/test-build-reuse-restore.sh [WORKDIR]
set -uo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="${1:-$(mktemp -d)}"
mkdir -p "$work/bin"
pass=0; fail=0

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1: $2"; }

cat > "$work/bin/curl" <<'STUB'
#!/usr/bin/env bash
# Fake curl: serves files from $STUB by URL shape; unknown -> exit 22 like curl -f.
out=""; name=""; url=""
echo "$*" >> "$STUB/requests"
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    --data-urlencode) case "$2" in name=*) name="${2#name=}" ;; esac; shift 2 ;;
    http*) url="$1"; shift ;;
    *) shift ;;
  esac
done
case "$url" in
  */actions/artifacts) src="$STUB/list-$name.json" ;;
  */actions/artifacts/*/zip) id="${url%/zip}"; src="$STUB/zip-${id##*/}.zip" ;;
  */actions/runs/*) src="$STUB/run-${url##*/}.json" ;;
  */commits/*/pulls) src="$STUB/pulls.json" ;;
  */pulls) src="$STUB/branch-pulls.json" ;;
  */issues/*/events) id="${url%/events}"; src="$STUB/events-${id##*/}.json" ;;
  */repos/*/*) src="$STUB/repo.json" ;;
  *) exit 22 ;;
esac
if [ -f "$src.403" ]; then echo "curl: (22) The requested URL returned error: 403" >&2; exit 22; fi
[ -f "$src" ] || exit 22
if [ -n "$out" ]; then cp "$src" "$out"; else cat "$src"; fi
STUB
chmod +x "$work/bin/curl"

# Origin: v1.0.0 plus a squash-merged feature on main => version 1.1.0. main
# also moved while the PR was open. The checkout under test only has main, so
# the PR heads have to be fetched.
origin="$work/origin"; mkdir -p "$origin"; git -C "$origin" init -q -b main; cd "$origin" || exit 1
echo a > f; git add f; git commit -q -m "chore: init"; git tag v1.0.0
branch() { # name file content: one commit on top of main; prints its sha
  git checkout -q -b "$1" main; echo "$3" > "$2"; git add "$2"; git commit -q -m "feat: $1"
  git rev-parse HEAD; git checkout -q main
}
pr_head="$(branch pr g b)"
other_head="$(branch other h evil)"
conflict_head="$(branch conflict f theirs)"
echo moved > f; git commit -q -am "chore: move"
git merge -q --squash pr >/dev/null 2>&1; git commit -q -m "feat: add x" -m "* feat: add x"
squash="$(git rev-parse HEAD)"
tree="$(git rev-parse 'HEAD^{tree}')"; key="build-$tree"
repo="$work/repo"
git clone -q --no-local --single-branch --branch main "file://$origin" "$repo"
cd "$repo" || exit 1
git cat-file -e "$pr_head^{commit}" 2>/dev/null && bad "setup" "PR head already in the checkout"

artifact() { # id run-id created
  printf '{"id":%s,"name":"x","expired":false,"created_at":"%s","workflow_run":{"id":%s,"head_repository_id":42,"repository_id":42}}' "$1" "$3" "$2"
}
run_json() { # path [head-sha] [event] [branch]
  printf '{"conclusion":"success","event":"%s","head_branch":"%s","head_sha":"%s","path":"%s","head_repository":{"full_name":"zannagh/demo"}}' \
    "${3:-pull_request}" "${4:-feat/x}" "${2-$pr_head}" "$1"
}
marker_zip() { # dest marker-json
  local d; d="$(mktemp -d)"; printf '%s' "$2" > "$d/build-reuse.json"; (cd "$d" && zip -q m.zip build-reuse.json); cp "$d/m.zip" "$1"
}
files_zip() { # dest
  local d; d="$(mktemp -d)"; mkdir "$d/dist"; echo built > "$d/dist/app.txt"; (cd "$d" && zip -q -r f.zip dist); cp "$d/f.zip" "$1"
}

fx="$root/tests/fixtures/build-reuse"

# new_stub NAME: API with run 200 (pr.yml, older) and run 201 (lint.yml, newer).
new_stub() {
  STUB="$work/$1"; mkdir -p "$STUB"; export STUB
  echo '{"id":42}' > "$STUB/repo.json"
  cp "$fx/pulls-default.json" "$STUB/pulls.json"
  cp "$fx/pulls-default.json" "$STUB/branch-pulls.json"
  echo '[{"event":"merged"}]' > "$STUB/events-7.json"
  run_json .github/workflows/pr.yml > "$STUB/run-200.json"
  run_json .github/workflows/lint.yml > "$STUB/run-201.json"
  printf '{"artifacts":[%s,%s]}' "$(artifact 11 201 2026-12-02T00:00:00Z)" "$(artifact 10 200 2026-12-01T00:00:00Z)" > "$STUB/list-$key.json"
  marker_zip "$STUB/zip-11.zip" "{\"tree\":\"$tree\",\"version\":\"1.1.0\"}"
  marker_zip "$STUB/zip-10.zip" "{\"tree\":\"$tree\",\"version\":\"1.1.0\"}"
  printf '{"artifacts":[%s]}' "$(artifact 20 200 2026-12-01T00:00:00Z)" > "$STUB/list-$key-files.json"
  files_zip "$STUB/zip-20.zip"
}

restore() { # _ [want_path] [workflow]; env CALLER_VERSION, EVENTS: runs restore.sh, sets $log and $outputs
  local o="$work/out-$RANDOM"; : > "$o"
  log="$(cd "$repo" && PATH="$work/bin:$PATH" API=https://api.test REPO=zannagh/demo GH_TOKEN=dummy GITHUB_OUTPUT="$o" \
    RUNNER_TEMP="$work" NAME=build EVENTS="${EVENTS:-pull_request}" CALLER_VERSION="${CALLER_VERSION:-}" WORKFLOW="${3-.github/workflows/pr.yml}" WANT_PATH="${2:-}" \
    PREFIX=v DEFAULT_BRANCH=main "$root/build-reuse/restore.sh" 2>&1)"
  outputs="$(cat "$o")"
}
out() { printf '%s\n' "$outputs" | sed -n "s/^$1=//p" | tail -1; }
want() { # name key value
  [ "$(out "$2")" = "$3" ] && ok "$1" || bad "$1" "want $2=$3, got '$(out "$2")' ($log)"
}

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
marker_zip "$STUB/zip-12.zip" "{\"tree\":\"$tree\",\"version\":\"1.1.0\"}"
restore x "$dest"
want "forged newest: next candidate wins" run-id 200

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
new_stub base-other; cp "$fx/pulls-other-base.json" "$STUB/pulls.json"
base_case other "#8 into evil"
new_stub base-mixed; cp "$fx/pulls-mixed.json" "$STUB/pulls.json"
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
new_stub branch-side; cp "$fx/pulls-mixed.json" "$STUB/branch-pulls.json" # commit list is clean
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
