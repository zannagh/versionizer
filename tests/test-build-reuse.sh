#!/usr/bin/env bash
# Tests build-reuse/tree-key.sh and build-reuse/select-artifact.sh.
# Usage: tests/test-build-reuse.sh [WORKDIR]
set -uo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fx="$root/tests/fixtures/build-reuse"
sel="$root/build-reuse/select-artifact.sh"
work="${1:-$(mktemp -d)}"
mkdir -p "$work"
pass=0; fail=0

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1: $2"; }

expect() { # name want-exit want-substring cmd...
  local name="$1" want="$2" sub="$3" out rc
  shift 3
  out="$("$@" 2>&1)"; rc=$?
  if [ "$rc" = "$want" ] && [[ "$out" == *"$sub"* ]]; then ok "$name"
  else bad "$name" "want exit $want containing '$sub', got exit $rc: $out"; fi
}

cand() { "$sel" candidates 42 < "$fx/$1"; }
runchk() { # fixture [events] [default-branch] [workflow]
  "$sel" check-run zannagh/demo --events "${2:-pull_request}" ${3:+--default-branch "$3"} ${4:+--workflow "$4"} < "$fx/$1"
}
cand_noid() { "$sel" candidates "" < "$fx/artifacts-hit.json"; }
filesart() { "$sel" files-artifact "$1" < "$fx/artifacts-hit.json"; }
garbage() { echo nonsense | "$sel" candidates 42; }

test_keys() {
  local repo="$work/key" tree prtree
  mkdir -p "$repo"; git -C "$repo" init -q -b main
  cd "$repo" || exit 1
  echo a > f; git add f; git commit -q -m one
  tree="$(git rev-parse 'HEAD^{tree}')"
  [ "$("$root/build-reuse/tree-key.sh")" = "build-$tree" ] && ok "key default name" || bad "key default name" "mismatch"
  [ "$("$root/build-reuse/tree-key.sh" dist)" = "dist-$tree" ] && ok "key custom name" || bad "key custom name" "mismatch"
  git commit -q --allow-empty -m same-tree
  [ "$("$root/build-reuse/tree-key.sh")" = "build-$tree" ] && ok "key stable across empty commit" || bad "key stable" "changed"
  echo b > f; git commit -q -am two
  [ "$("$root/build-reuse/tree-key.sh")" != "build-$tree" ] && ok "key changes with content" || bad "key changes" "same"
  # A merge of a PR into an unchanged base has the PR's tree.
  git checkout -q -b pr; echo c > g; git add g; git commit -q -m pr
  prtree="$(git rev-parse 'HEAD^{tree}')"
  git checkout -q main; git merge -q --no-ff pr -m merge
  [ "$(git rev-parse 'HEAD^{tree}')" = "$prtree" ] && ok "merge of unchanged base keeps PR tree" || bad "merge tree" "differs"
  cd "$root" || exit 1
}

test_marker() {
  local repo="$work/key" out="$work/marker/m.json" needs
  needs='{"build":{"result":"success"},"unit":{"result":"success"},"e2e":{"result":"skipped"},"lint":{"result":"failure"}}'
  cd "$repo" || exit 1
  GITHUB_RUN_ID=777 "$root/build-reuse/write-marker.sh" "$out" "$needs"
  [ "$(jq -r .tree "$out")" = "$(git rev-parse 'HEAD^{tree}')" ] && ok "marker tree" || bad "marker tree" "mismatch"
  [ "$(jq -r .run_id "$out")" = "777" ] && ok "marker run id" || bad "marker run id" "mismatch"
  [ "$(jq -c .passed_jobs "$out")" = '["build","unit"]' ] && ok "marker lists passed jobs only" || bad "marker jobs" "$(jq -c .passed_jobs "$out")"
  "$root/build-reuse/write-marker.sh" "$out"
  [ "$(jq -c .passed_jobs "$out")" = '[]' ] && ok "marker without needs" || bad "marker no needs" "not empty"
  cd "$root" || exit 1
}

# Throwaway repo: tag v1.0.0 on main, branch pr with the given commit subjects.
new_pr_repo() { # name subject...
  local r="$work/$1"; shift
  mkdir -p "$r"; git -C "$r" init -q -b main; cd "$r" || exit 1
  echo a > f; git add f; git commit -q -m "chore: init"; git tag v1.0.0
  git checkout -q -b pr
  local i=0 sub
  for sub in "$@"; do i=$((i + 1)); echo "$i" > "p$i"; git add "p$i"; git commit -q -m "$sub"; done
}
expected() { "$root/build-reuse/expected-version.sh" --base main --head pr --title "$1" | sed -n 's/^version=//p'; }
squash_merge() { # title: squash pr into main like GitHub
  local title="$1" body
  body="$(git log --reverse --no-merges --format='* %s' main..pr)"
  git checkout -q main; git merge -q --squash pr; git commit -q -m "$title" -m "$body"
}
vexpect() { [ "$2" = "$3" ] && ok "$1" || bad "$1" "want '$3', got '$2'"; }
marker_check() { "$sel" check-marker "$1" "$2" < "$work/m.json"; }
marker_verdict() { printf '{"tree":"%s"}' "$1" | "$sel" check-marker "$1" "$2"; }
marker_garbage() { echo nonsense | "$sel" check-marker t v; }

test_versions() {
  new_pr_repo v1 "feat: add x" "fix: y"
  vexpect "expected: feat title" "$(expected 'feat: add x')" 1.1.0
  vexpect "expected: bullets decide, not the title" "$(expected 'fix: tidy')" 1.1.0
  new_pr_repo v2 "fix: y" "feat!: break z"
  vexpect "expected: breaking bullet under fix title" "$(expected 'fix: y')" 2.0.0
  new_pr_repo v3 "docs: readme"
  vexpect "expected: nothing releasable" "$(expected 'docs: readme')" ""
  [ -z "$(git status --porcelain)" ] && [ "$(git branch --show-current)" = pr ] && ok "expected leaves checkout alone" || bad "checkout touched" "dirty"
  [ "$(git worktree list | wc -l | tr -d ' ')" = 1 ] && ok "expected removes its worktree" || bad "worktree" "left over"

  new_pr_repo v4 "feat: add x"
  local exp tree
  exp="$(expected 'feat: add x')"
  squash_merge "feat: add x"
  tree="$(git rev-parse 'HEAD^{tree}')"
  vexpect "merge: head-version equals expected" "$("$root/build-reuse/head-version.sh")" "$exp"
  printf '{"tree":"%s","version":"%s"}' "$tree" "$exp" > "$work/m.json"
  expect "marker: tree and version match" 0 "" marker_check "$tree" "$exp"
  expect "marker: version mismatch" 1 "version mismatch" marker_check "$tree" 1.2.0
  expect "marker: tree mismatch" 1 "tree mismatch" marker_check "0000000" "$exp"
  expect "marker: no version = verdict only" 0 "" marker_verdict "$tree" 1.2.0
  expect "marker: unreadable" 1 "unreadable" marker_garbage

  # Same tree, but main gained a releasable commit before the merge.
  new_pr_repo v5 "fix: small"
  exp="$(expected 'fix: small')"
  git checkout -q main; git commit -q --allow-empty -m "feat: elsewhere"
  squash_merge "fix: small"
  tree="$(git rev-parse 'HEAD^{tree}')"
  printf '{"tree":"%s","version":"%s"}' "$tree" "$exp" > "$work/m.json"
  vexpect "drift: expected was patch" "$exp" 1.0.1
  vexpect "drift: main computes minor" "$("$root/build-reuse/head-version.sh")" 1.1.0
  expect "drift: same tree, version mismatch" 1 "version mismatch" marker_check "$tree" "$("$root/build-reuse/head-version.sh")"
  cd "$root" || exit 1
}

test_strict() {
  local d="$work/strict"; mkdir -p "$d"
  # B1: a marker that records an empty version never matches a real version.
  printf '{"tree":"T","version":""}' > "$d/empty.json"
  printf '{"tree":"T","version":"1.1.0"}' > "$d/v.json"
  printf '{"tree":"T"}' > "$d/none.json"
  expect "B1: empty version vs 1.1.0" 1 "version mismatch" bash -c "'$sel' check-marker T 1.1.0 < '$d/empty.json'"
  expect "B1: empty version vs empty" 0 "" bash -c "'$sel' check-marker T '' < '$d/empty.json'"
  expect "B1: versioned marker vs none" 1 "version mismatch" bash -c "'$sel' check-marker T '' < '$d/v.json'"
  expect "B1: verdict-only marker without path" 0 "" bash -c "'$sel' check-marker T 1.1.0 < '$d/none.json'"
  expect "B1: marker without version, path set" 1 "no version" bash -c "'$sel' check-marker T 1.1.0 --require-version < '$d/none.json'"
  expect "B1: versioned marker, path set" 0 "" bash -c "'$sel' check-marker T 1.1.0 --require-version < '$d/v.json'"
  # write-marker records a version key only when it has a version.
  cd "$work/key" || exit 1
  "$root/build-reuse/write-marker.sh" "$d/w1.json" "" ""
  "$root/build-reuse/write-marker.sh" "$d/w2.json" "" 2.0.0
  [ "$(jq 'has("version")' "$d/w1.json")" = false ] && ok "B1: no version, no key" || bad "B1 marker key" "present"
  [ "$(jq -r .version "$d/w2.json")" = 2.0.0 ] && ok "marker records version" || bad "marker version" "missing"
  # B1: expected-version fails loudly outside a PR checkout.
  new_pr_repo v7 "feat: x"
  expect "B1: expected-version fails without PR head" 1 "not found" "$root/build-reuse/expected-version.sh" --base main --title "feat: x"
  new_pr_repo v8 "Add the thing"
  expect "expected: non-conventional title fails" 1 "cannot compute a version" "$root/build-reuse/expected-version.sh" --base main --head pr --title "Add the thing"
  expect "expected: unknown type fails" 1 "cannot compute a version" "$root/build-reuse/expected-version.sh" --base main --head pr --title "Update: the thing"
  vexpect "expected: failure prints no version" "$(expected 'Add the thing' 2>/dev/null)" ""
  [ "$(git worktree list | wc -l | tr -d ' ')" = 1 ] && ok "expected removes its worktree on failure" || bad "worktree" "left over"
  new_pr_repo v9 "feat: x"
  vexpect "expected: releasable bullet computes despite the title" "$(expected 'Add the thing')" 1.1.0
  step_case "soft: non-conventional title does not fail" "Add the thing" ""
  [[ "$step_log" == *"::warning"* ]] && ok "soft: warns" || bad "soft warning" "$step_log"
  step_case "soft: computable title" "feat: x" 1.1.0
  [[ "$step_log" != *"::warning"* ]] && ok "soft: no warning when computed" || bad "soft warning" "$step_log"
  grep -q "if: inputs.path != '' && inputs.version != ''" "$root/build-reuse/save/action.yml" \
    && ok "soft: save uploads no files without a version" || bad "save condition" "missing"
  # S4: both uploads overwrite on re-run.
  [ "$(grep -c 'overwrite: true' "$root/build-reuse/save/action.yml")" = 2 ] && ok "S4: uploads overwrite" || bad "S4" "overwrite missing"
  cd "$root" || exit 1
}

# step_case NAME TITLE VERSION: run the action step in a PR merge checkout.
step_case() {
  local o="$work/step-out"; : > "$o"
  new_pr_repo "step-$RANDOM$RANDOM" "Add the thing"
  if [ "$2" = "feat: x" ]; then git commit -q --allow-empty -m "feat: x"; fi
  git update-ref refs/remotes/origin/main main
  git checkout -q --detach main; git merge -q --no-ff pr -m merge
  step_log="$(BASE=main TITLE="$2" PREFIX=v GITHUB_OUTPUT="$o" "$root/build-reuse/expected-version-step.sh" 2>&1)" \
    && [ "$(cat "$o")" = "version=$3" ] && ok "$1" || bad "$1" "$(cat "$o") $step_log"
}

test_head_branch() { # S1
  new_pr_repo v6 "feat: add x"
  git checkout -q main; git merge -q --ff-only pr; git commit -q --allow-empty -m "fix: later"
  git update-ref refs/remotes/origin/main main
  vexpect "S1: tip of default branch" "$("$root/build-reuse/head-version.sh" v main)" 1.1.0
  git checkout -q --detach main~1
  vexpect "S1: not the tip gives no version" "$("$root/build-reuse/head-version.sh" v main)" ""
  cd "$root" || exit 1
}

test_keys
test_marker
test_versions
test_strict
test_head_branch

expect "hit: newest candidate first" 0 "111"                 cand artifacts-hit.json
expect "hit: run accepted"           0 ""                     runchk run-hit.json
expect "expired artifact"            1 "artifact expired"     cand artifacts-expired.json
expect "no artifact"                 1 "no artifact"          cand artifacts-none.json
expect "fork artifact"               1 "another repository"   cand artifacts-fork.json
expect "API error (candidates)"      1 "Bad credentials"      cand api-error.json
expect "failed run"                  1 "did not succeed"      runchk run-failed.json
expect "push-event run"              1 "event is push"        runchk run-push.json
expect "push-event run allowed"      0 ""                     runchk run-push.json pull_request,push main
expect "S2: push from feature branch" 1 "not the default branch" runchk run-push-feature.json pull_request,push main
expect "S2: push without default branch" 1 "not the default branch" runchk run-push.json pull_request,push
expect "S3: right workflow"          0 ""                     runchk run-hit.json pull_request "" .github/workflows/pr.yml
expect "S3: lint workflow rejected"  1 "workflow .github/workflows/lint.yml" runchk run-lint.json pull_request "" .github/workflows/pr.yml
expect "nit: empty repo id is an API error, not a fork" 1 "repository id missing" cand_noid
expect "files artifact of run"       0 "2"                    filesart 111
expect "files artifact missing"      1 "not found"            filesart 999
pulls() { "$sel" check-pulls main --head @HEAD@ "${2:-zannagh/demo}" < "$fx/$1"; }
runprs() { printf '{"conclusion":"success","event":"pull_request","head_repository":{"full_name":"zannagh/demo"},"pull_requests":[{"base":{"ref":"%s"}}]}' "$1" \
  | "$sel" check-run zannagh/demo --default-branch main; }
events() { printf '[{"event":"%s"}]' "$1" | "$sel" check-events; }
moved_at() { # RUN_CREATED_AT CHANGE_TIME...
  local run="$1"; shift
  printf '%s\n' "$@" | jq -R '{event: "base_ref_changed", created_at: .}' | jq -s . | "$sel" check-events "$run"
}
expect "base: only into default"     0 "7"                    pulls pulls-default.json
expect "base: empty list"            1 "no pull request"      pulls pulls-empty.json
expect "base: non-default base"      1 "#8 into evil"         pulls pulls-other-base.json
expect "base: mixed bases"           1 "#8 into evil"         pulls pulls-mixed.json
expect "base: stacked PR ignored"    0 "413"                  pulls pulls-stacked.json
expect "base: same head, other base" 1 "#415 into evil"       pulls pulls-side-branch.json
expect "base: only contains commit"  1 "no pull request"      pulls pulls-contains-only.json
expect "base: fork PR ignored"       0 "7"                    pulls pulls-fork.json
expect "base: only a fork PR"        1 "no pull request"      pulls pulls-fork-only.json
expect "base: repo case ignored"     0 "7"                    pulls pulls-default.json Zannagh/Demo
named() { "$sel" check-pulls main --allow-empty < "$fx/$1"; }
expect "branch: empty list is fine"  0 ""                     named pulls-empty.json
expect "branch: non-default base"    1 "#8 into evil"         named pulls-mixed.json
expect "base: run lists default"     0 ""                     runprs main
expect "base: run lists another"     1 "another branch"       runprs evil
expect "base: unchanged"             0 "1"                    events merged
expect "base: retargeted"            1 "was changed"          events base_ref_changed
expect "base: auto retargeted"       1 "was changed"          events automatic_base_change_succeeded
expect "base: run after the change"  0 "1"                    moved_at 2026-12-26T23:57:57Z 2026-12-26T23:49:29Z
expect "base: run before the change" 1 "was changed"          moved_at 2026-12-26T23:40:00Z 2026-12-26T23:49:29Z
expect "base: run 59 s after"        1 "was changed"          moved_at 2026-12-26T23:50:28Z 2026-12-26T23:49:29Z
expect "base: run 60 s after"        0 "1"                    moved_at 2026-12-26T23:50:29Z 2026-12-26T23:49:29Z
expect "base: run between changes"   1 "was changed"          moved_at 2026-12-26T12:00:00Z 2026-12-26T11:00:00Z 2026-12-26T13:00:00Z
expect "base: run time unknown"      1 "was changed"          moved_at "" 2026-12-26T23:49:29Z
expect "base: change time unknown"   1 "was changed"          moved_at 2026-12-26T23:57:57Z ""
expect "fork head repository"        1 "fork"                 runchk run-fork.json
expect "API error (run)"             1 "Bad credentials"      runchk api-error.json
expect "garbage input"               1 "not JSON"             garbage
expect "usage"                       1 "usage"                "$sel"

echo "passed=$pass failed=$fail"
[ "$fail" = 0 ]
