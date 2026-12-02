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
