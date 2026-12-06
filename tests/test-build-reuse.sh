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
runchk() { "$sel" check-run zannagh/demo "${2:-pull_request}" < "$fx/$1"; }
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

test_keys
test_marker
test_versions

expect "hit: newest candidate first" 0 "111"                 cand artifacts-hit.json
expect "hit: run accepted"           0 ""                     runchk run-hit.json
expect "expired artifact"            1 "artifact expired"     cand artifacts-expired.json
expect "no artifact"                 1 "no artifact"          cand artifacts-none.json
expect "fork artifact"               1 "another repository"   cand artifacts-fork.json
expect "API error (candidates)"      1 "Bad credentials"      cand api-error.json
expect "failed run"                  1 "did not succeed"      runchk run-failed.json
expect "push-event run"              1 "event is push"        runchk run-push.json
expect "push-event run allowed"      0 ""                     runchk run-push.json pull_request,push
expect "fork head repository"        1 "fork"                 runchk run-fork.json
expect "API error (run)"             1 "Bad credentials"      runchk api-error.json
expect "garbage input"               1 "not JSON"             garbage
expect "usage"                       1 "usage"                "$sel"

echo "passed=$pass failed=$fail"
[ "$fail" = 0 ]
