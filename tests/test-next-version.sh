#!/usr/bin/env bash
# Builds throwaway git repos and checks release/next-version.sh and
# release/read-mode.sh. Usage: tests/test-next-version.sh [WORKDIR]
# Repos are created under WORKDIR (default: a fresh mktemp dir) and left there.
set -uo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="${1:-$(mktemp -d)}"
mkdir -p "$work"
pass=0; fail=0

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

new_repo() {
  repo="$work/$1"
  mkdir -p "$repo"
  git -C "$repo" init -q -b main
  cd "$repo" || exit 1
}
c() { git commit -q --allow-empty "$@"; }
get() { printf '%s\n' "$out" | sed -n "s/^$1=//p"; }

run() { out="$("$root/release/next-version.sh" "$@" 2>&1)"; }

check() { # name expected-releasable expected-version
  local got_r got_v
  got_r="$(get releasable)"; got_v="$(get version)"
  if [ "$got_r" = "$2" ] && [ "$got_v" = "$3" ]; then
    pass=$((pass + 1)); echo "ok   $1 -> releasable=$got_r version=$got_v"
  else
    fail=$((fail + 1)); echo "FAIL $1: want releasable=$2 version=$3, got releasable=$got_r version=$got_v"
    printf '%s\n' "$out" | sed 's/^/     /'
  fi
}

new_repo fix-only; c -m "chore: init"; git tag v1.2.3; c -m "fix: null deref"; c -m "docs: typo"
run; check "fix only" true 1.2.4

new_repo feat; c -m "chore: init"; git tag v1.2.3; c -m "fix: a"; c -m "feat(ui): b"
run; check "feat (beats fix)" true 1.3.0

new_repo feat-bang; c -m "chore: init"; git tag v1.2.3; c -m "feat!: drop api"
run; check "feat!" true 2.0.0

new_repo scoped-bang; c -m "chore: init"; git tag v1.2.3; c -m "fix(api)!: change shape"
run; check "fix(scope)!" true 2.0.0

new_repo footer; c -m "chore: init"; git tag v1.2.3
c -m "refactor: rework" -m "BREAKING CHANGE: config format changed"
run; check "BREAKING CHANGE footer" true 2.0.0

new_repo chore-only; c -m "chore: init"; git tag v1.2.3
c -m "chore: deps"; c -m "ci: pin"; c -m "docs: x"; c -m "build: y"; c -m "test: z"; c -m "refactor: r"; c -m "style: s"
run; check "chore only" false ""

new_repo zero-breaking; c -m "chore: init"; git tag v0.3.1; c -m "feat!: remove flag"
run; check "0.x breaking -> minor" true 0.4.0

new_repo zero-feat; c -m "chore: init"; git tag v0.3.1; c -m "feat: add flag"
run; check "0.x feat -> minor" true 0.4.0

new_repo tagged-head; c -m "feat: x"; git tag v1.0.0; c -m "feat: y"; git tag v1.1.0
run; check "HEAD already tagged" false 1.1.0
[ "$(get reason)" = "HEAD is already tagged v1.1.0" ] && pass=$((pass + 1)) || { fail=$((fail + 1)); echo "FAIL tagged reason"; }

new_repo no-tags; c -m "feat: first"; c -m "fix: second"
run; check "no tags, feat -> 0.1.0" true 0.1.0

new_repo prerelease-tags; c -m "chore: init"; git tag v1.0.0; c -m "fix: a"; git tag v1.1.0-pre.4; c -m "fix: b"
run; check "prerelease tags ignored" true 1.0.1

new_repo prefix; c -m "chore: init"; git tag rel-2.0.0; c -m "feat: a"
run --prefix rel-; check "custom tag prefix" true 2.1.0
[ "$(get tag)" = "rel-2.1.0" ] && pass=$((pass + 1)) || { fail=$((fail + 1)); echo "FAIL prefix tag"; }

new_repo changelog; c -m "chore: init"; git tag v1.0.0
c -m "feat(ui): new button"; c -m "fix: crash"; c -m "perf: faster"; c -m "docs: readme"
c -m "feat!: new api"; c -m "random message"
run --changelog-file "$work/changelog.md"
for want in '### Breaking changes' '- new api' '### Features' '- **ui**: new button' \
  '### Fixes' '- crash' '- faster' '### Other' '- readme' '- random message'; do
  if grep -qF -- "$want" "$work/changelog.md"; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1)); echo "FAIL changelog missing: $want"
  fi
done
order="$(grep '^###' "$work/changelog.md" | tr '\n' '|')"
[ "$order" = "### Breaking changes|### Features|### Fixes|### Other|" ] \
  && { pass=$((pass + 1)); echo "ok   changelog grouped: $order"; } \
  || { fail=$((fail + 1)); echo "FAIL changelog order: $order"; }

ok_if() { # name condition-exit-status
  if [ "$2" -eq 0 ]; then pass=$((pass + 1)); echo "ok   $1"
  else fail=$((fail + 1)); echo "FAIL $1"; printf '%s\n' "$out" | sed 's/^/     /'; fi
}

# 2: an already-tagged HEAD still writes an (empty) changelog file
new_repo tagged-changelog; c -m "feat: x"; git tag v1.0.0
run --changelog-file "$work/tagged.md"; rc=$?
[ "$rc" -eq 0 ] && [ -f "$work/tagged.md" ] && [ ! -s "$work/tagged.md" ]; ok_if "tagged HEAD writes empty changelog" $?

# 3: non-stable tags on HEAD must not crash
new_repo only-floating; c -m "feat: a"; git tag v1
run; rc=$?; ok_if "floating tag only: exit 0" "$rc"; check "floating tag only" true 0.1.0
new_repo only-pre; c -m "feat: a"; git tag v1.3.0-pre.1
run; rc=$?; ok_if "prerelease tag only: exit 0" "$rc"; check "prerelease tag only" true 0.1.0
new_repo pre-and-stable; c -m "feat: a"; git tag v1.3.0-pre.1; git tag v1.3.0
run; rc=$?; ok_if "prerelease plus stable: exit 0" "$rc"; check "prerelease plus stable" false 1.3.0
new_repo many-tags; c -m "chore: init"
for i in $(seq 0 99); do git tag "v1.$i.0"; done
c -m "feat: more"
run; rc=$?; ok_if "100 stable tags: exit 0" "$rc"; check "100 stable tags" true 1.100.0

# 4: only the tip of the branch releases
new_repo old-commit; c -m "chore: init"; git tag v1.2.0; c -m "fix: old"; c -m "feat: new"; git tag v1.3.0
git checkout -q main~1
run --branch-ref main; rc=$?; ok_if "old commit: exit 0" "$rc"; check "HEAD behind branch tip" false ""
case "$(get reason)" in *"not the tip of main"*) ok_if "old commit reason" 0 ;; *) ok_if "old commit reason" 1 ;; esac
git checkout -q main; git tag -d v1.3.0 > /dev/null; c -m "fix: tip"
run --branch-ref main; check "HEAD at branch tip" true 1.3.0

# 7: an existing tag for the computed version fails the run
new_repo tag-elsewhere; c -m "chore: init"; git tag v1.2.0
git checkout -q -b other; c -m "chore: x"; git tag v1.3.0; git checkout -q main
c -m "feat: y"
run; rc=$?
[ "$rc" -ne 0 ] && printf '%s' "$out" | grep -F "tag v1.3.0 already exists" > /dev/null; ok_if "existing tag elsewhere fails" $?

# 8: merge commit subjects and squash body bullets count
new_repo merge-subject; c -m "chore: init"; git tag v1.0.0
git checkout -q -b topic; c -m "wip"; git checkout -q main
git merge -q --no-ff -m "feat: x" topic
run; check "merge commit subject feat" true 1.1.0
new_repo merge-plain; c -m "chore: init"; git tag v1.0.0
git checkout -q -b topic; c -m "wip"; git checkout -q main
git merge -q --no-ff -m "Merge branch 'topic'" topic
run --changelog-file "$work/merge-plain.md"; check "plain merge ignored" false ""
! grep -F "Merge branch" "$work/merge-plain.md" > /dev/null; ok_if "plain merge not in changelog" $?
new_repo squash-bang; c -m "chore: init"; git tag v1.0.0
c -m "chore: squash" -m "* feat!: x
* fix: y"
run; check "squash bullet feat!" true 2.0.0
new_repo squash-dash; c -m "chore: init"; git tag v1.0.0
c -m "chore: squash" -m "- fix(core): y"
run; check "squash dash bullet ignored" false ""

# 9: BREAKING CHANGE only counts in the last paragraph
new_repo footer-mid; c -m "chore: init"; git tag v1.2.3
c -m "docs: notes" -m "BREAKING CHANGE: just an example in prose
more text" -m "closing paragraph"
run; check "BREAKING CHANGE outside footer" false ""
new_repo footer-hyphen; c -m "chore: init"; git tag v1.2.3
c -m "refactor: r" -m "details" -m "BREAKING-CHANGE: gone"
run; check "BREAKING-CHANGE footer" true 2.0.0

# 10: a huge body must not hide the footer
new_repo huge-body; c -m "chore: init"; git tag v1.2.3
c -m "refactor: big" -m "$(printf 'BREAKING CHANGE: x\n'; seq 1 20000)"
run; check "huge body footer" true 2.0.0

# 11: versions with leading zeros are not stable tags
new_repo leading-zero; c -m "chore: init"; git tag v1.0.0; c -m "chore: a"; git tag v1.08.0
c -m "feat: b"
run; check "leading zero tag ignored" true 1.1.0

# Footer and merge rules
new_repo trailer-co; c -m "chore: init"; git tag v1.2.3
c -m "feat: x" -m "BREAKING CHANGE: gone" -m "Co-authored-by: A <a@example.invalid>"
run; check "BREAKING footer then Co-authored-by paragraph" true 2.0.0
new_repo trailer-signed; c -m "chore: init"; git tag v1.2.3
c -m "feat: x" -m "BREAKING CHANGE: gone" -m "Signed-off-by: A <a@example.invalid>"
run; check "BREAKING footer then Signed-off-by paragraph" true 2.0.0
new_repo trailer-same-par; c -m "chore: init"; git tag v1.2.3
c -m "feat: x" -m "BREAKING CHANGE: gone
Co-authored-by: A <a@example.invalid>"
run; check "BREAKING and trailer in one paragraph" true 2.0.0
new_repo trailer-dashes; c -m "chore: init"; git tag v1.2.3
c -m "feat: x" -m "BREAKING-CHANGE: gone" -m "---------" -m "Co-authored-by: A <a@example.invalid>"
run; check "BREAKING footer then dashes and trailers" true 2.0.0
new_repo merge-bang; c -m "chore: init"; git tag v1.0.0
git checkout -q -b topic; c -m "wip"; git checkout -q main
git merge -q --no-ff -m "Merge pull request #1 from o/topic" -m "feat!: new api" topic
run; check "merge body feat! -> major" true 2.0.0
new_repo docs-dash; c -m "chore: init"; git tag v1.0.0
c -m "docs: notes" -m "- feat!: example
- WARNING!: text"
run; check "dash bullet in docs body" false ""
new_repo indented-bullet; c -m "chore: init"; git tag v1.0.0
c -m "chore: squash" -m "  * feat!: indented"
run; check "indented bullet ignored" false ""
new_repo unknown-bullet; c -m "chore: init"; git tag v1.0.0
c -m "chore: squash" -m "* WARNING!: text"
run; check "unknown bullet type ignored" false ""

# 5: a tagged commit behind the tip still reports head_tagged
new_repo tagged-behind; c -m "feat: a"; git tag v1.0.0; c -m "fix: b"
git checkout -q main~1
run --branch-ref main
[ "$(get head_tagged)" = "true" ] && [ "$(get tag)" = "v1.0.0" ] && [ "$(get releasable)" = "false" ]; ok_if "tagged HEAD behind tip: head_tagged" $?

# 6: --latest only for the highest stable version
new_repo latest; c -m "chore: init"; git tag v1.9.0; git tag v2.0.0-pre.1; git tag v1.2.0
il() { out="$("$root/release/is-latest.sh" "$@" 2>&1)"; }
il v v1.2.4; [ "$out" = "false" ]; ok_if "lower version not latest" $?
il v v1.10.0; [ "$out" = "true" ]; ok_if "higher version is latest" $?
il v v1.9.0; [ "$out" = "true" ]; ok_if "equal to highest is latest" $?

# Floating major tag: only for the released major, only for its highest release
new_repo major-tag; c -m "feat: a"; git tag v2.5.0; c -m "feat: b"; git tag v3.0.0; git tag v3.0.1-pre.1
mt() { out="$("$root/release/major-tag.sh" "$1" 2>&1)"; }
mt v3.0.0; [ "$out" = "v3" ]; ok_if "3.0.0 moves v3" $?
mt v2.5.0; [ "$out" = "v2" ]; ok_if "2.5.0 moves v2, never v3" $?
c -m "fix: c"; git tag v3.0.1
mt v3.0.0; [ "${out#*leaving v3 alone}" != "$out" ]; ok_if "older release does not move v3 back" $?
mt v3.0.1-pre.1; [ "${out#*not a stable}" != "$out" ]; ok_if "prerelease moves nothing" $?

mode_case() { # name expected input [file-content]
  local f="$work/mode-$1.yml" got
  : > "$f.tmp"; mv "$f.tmp" "$f"
  if [ -n "${4-}" ]; then printf '%s\n' "$4" > "$f"; else mv "$f" "$f.absent"; fi
  got="$("$root/release/read-mode.sh" "$3" "$f" 2>&1)"
  if [ "$got" = "$2" ]; then pass=$((pass + 1)); echo "ok   mode $1 -> $got"
  else fail=$((fail + 1)); echo "FAIL mode $1: want $2, got $got"; fi
}
mode_case default dry-run ""
mode_case file release "" "mode: release"
mode_case file-comment off "" "mode: off  # paused"
mode_case input-wins dry-run "dry-run" "mode: release"
mode_case invalid-rejected "invalid mode 'bogus' (expected dry-run, release or off)" "bogus"

echo
echo "passed=$pass failed=$fail (repos in $work)"
[ "$fail" -eq 0 ]
