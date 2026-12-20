#!/usr/bin/env bash
# Runs check-pr-title/check-title.sh over a table of titles that must pass and
# titles that must fail. Usage: tests/test-check-title.sh [WORKDIR]
# Marker files are looked for under WORKDIR (default: a fresh mktemp dir).
set -uo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="${1:-$(mktemp -d)}"
mkdir -p "$work"
cd "$work" || exit 1
check="$root/check-pr-title/check-title.sh"
pass=0; fail=0
unset GITHUB_ACTIONS

t() { # want-exit-status name title [check-title.sh options...]
  local want="$1" name="$2" title="$3" rc
  shift 3
  out="$("$check" --title "$title" "$@" 2>&1)"; rc=$?
  if [ "$rc" -eq "$want" ]; then
    pass=$((pass + 1)); echo "ok   $name"
  else
    fail=$((fail + 1)); echo "FAIL $name: want exit $want, got $rc"
    printf '%s\n' "$out" | sed 's/^/     /'
  fi
}
has() { # name text: the output of the last run contains text
  if printf '%s\n' "$out" | grep -qF -- "$2"; then pass=$((pass + 1)); echo "ok   $1"
  else fail=$((fail + 1)); echo "FAIL $1: output lacks '$2'"; printf '%s\n' "$out" | sed 's/^/     /'; fi
}

# Every type the version calculation knows passes, and nothing else by default.
# shellcheck source=../release/commits.sh
. "$root/release/commits.sh"
for type in $CC_KNOWN_TYPES; do
  t 0 "known type $type" "$type: text"
done
[ "$CC_KNOWN_TYPES" = "feat fix perf refactor chore ci docs build test style revert" ]
t $? "known types are the documented ones" "feat: x"

t 0 "plain" "fix: null deref"
t 0 "scope" "feat(ui): new button"
t 0 "breaking" "feat!: drop api"
t 0 "scope and breaking" "fix(api)!: change shape"
t 0 "scope with dash, slash and dot" "chore(deps/a-b.c): bump"
t 0 "upper case type, as the calculator lowers it" "Fix: thing"
t 0 "several spaces after the colon" "docs:   readme"
t 0 "colon in the subject" "fix: a: b"
t 0 "72 characters" "fix: $(printf 'x%.0s' $(seq 1 67))"

t 1 "empty" ""
t 1 "no type" "update the readme"
t 1 "unknown type" "feature: x"
has "unknown type is named" "the type 'feature' is not allowed"
has "message shows the form" "type(optional-scope)!: subject"
has "message lists the types" "feat, fix, perf, refactor, chore, ci, docs, build, test, style, revert"
t 1 "no space after the colon" "fix:thing"
t 1 "no colon" "fix thing"
t 1 "no subject" "fix:"
t 1 "subject of one space" "fix: "
t 1 "subject of spaces only" "fix:    "
t 1 "empty scope" "fix(): thing"
t 1 "blank scope" "fix( ): thing"
t 1 "bang before the scope" "fix!(api): thing"
t 1 "space before the colon" "fix : thing"
t 1 "leading space" " fix: thing"
t 1 "digit in the type" "fix2: thing"
t 1 "merge title" "Merge pull request #1 from o/topic"
t 1 "revert title of GitHub" 'Revert "feat: x"'
t 0 "revert title, retitled" 'revert: "feat: x"'
t 1 "default title of Dependabot" "Bump x from 1 to 2"
t 0 "title of Dependabot with a prefix" "chore(deps): bump x from 1 to 2"
t 1 "73 characters" "fix: $(printf 'x%.0s' $(seq 1 68))"
has "length is reported" "it has 73 characters, the limit is 72"
t 0 "72 characters of two bytes each" "fix: $(printf 'ä%.0s' $(seq 1 67))"
LC_ALL=C t 0 "72 characters of two bytes each, C locale" "fix: $(printf 'ä%.0s' $(seq 1 67))"
t 1 "73 characters of two bytes each" "fix: $(printf 'ä%.0s' $(seq 1 68))"
has "length is reported in characters" "it has 73 characters, the limit is 72"
t 1 "second line" "fix: thing"$'\n'"feat!: other"
t 1 "leading newline" $'\n'"fix: thing"
t 1 "carriage return" "fix: thing"$'\r'

# Options
t 0 "max-length 0 turns the limit off" "fix: $(printf 'x%.0s' $(seq 1 300))" --max-length 0
t 0 "max-length raised" "fix: $(printf 'x%.0s' $(seq 1 68))" --max-length 100
t 1 "max-length lowered" "fix: abcdefghij" --max-length 10
t 1 "scope required, none given" "fix: thing" --require-scope true
t 0 "scope required, given" "fix(api): thing" --require-scope true
t 0 "own types, commas" "deps: bump" --types "feat, fix,deps"
t 0 "own types, newlines" "deps: bump" --types "feat"$'\n'"deps"
t 1 "own types leave out the default ones" "chore: x" --types "feat fix"
t 0 "empty types mean the default" "chore: x" --types ""
t 2 "types with other characters" "feat: x" --types 'feat $(id)'
mkdir -p "$work/glob"
(cd "$work/glob" && : > feat) || exit 1
cd "$work/glob" || exit 1
t 2 "types of * do not become file names" "feat: x" --types '*'
cd "$work" || exit 1
rm -rf "$work/glob"
t 2 "require-scope not a boolean" "feat: x" --require-scope yes
t 2 "max-length not a number" "feat: x" --max-length ten
t 2 "unknown option" "feat: x" --nope 1

# Output
t 0 "output of a breaking feat" "Feat(UI)!: x"
[ "$out" = $'type=feat\nscope=UI\nbreaking=1\nbump=major' ]; t $? "output: type, scope, breaking, bump" "feat: x"
for pair in "feat:minor" "fix:patch" "perf:patch" "refactor:none" "chore:none" "ci:none" \
  "docs:none" "build:none" "test:none" "style:none" "revert:none"; do
  t 0 "bump of ${pair%%:*}" "${pair%%:*}: x"; has "bump of ${pair%%:*} is ${pair##*:}" "bump=${pair##*:}"
  t 0 "bump of ${pair%%:*}!" "${pair%%:*}!: x"; has "bump of ${pair%%:*}! is major" "bump=major"
done

# Nothing in a title is evaluated: these would create the marker file.
marker="$work/evaluated"
rm -f "$marker"
hostile='fix: "quoted" '"'single'"' `touch '"$marker"'` $(touch '"$marker"') ${IFS} ; touch '"$marker"' | && \'
t 0 "quotes, backticks and \$() in a valid title" "$hostile" --max-length 0
t 1 "the same after a newline" "wip"$'\n'"$hostile" --max-length 0
has "a second line is shown on the title line" "  Title:    wip fix: \"quoted\""
t 1 "the same as a type" '$(touch '"$marker"'): x'
t 1 "workflow command on a second line" "wip"$'\n'"::set-output name=x::y"
if printf '%s\n' "$out" | grep -q '^::'; then
  fail=$((fail + 1)); echo "FAIL a title line starts a workflow command"
else
  pass=$((pass + 1)); echo "ok   no output line starts with a workflow command"
fi
t 1 "older log command in the title" "wip ##[error]x ##[group]y"
has "the older log command is broken up" "  Title:    wip ## [error]x ## [group]y"
if printf '%s\n' "$out" | grep -qF '##['; then
  fail=$((fail + 1)); echo "FAIL the output holds an older log command"
else
  pass=$((pass + 1)); echo "ok   no output holds an older log command"
fi
t 1 "older log command on a second line" "wip"$'\n'"##[error]x"
has "the same on the title line" "  Title:    wip ## [error]x"
t 0 "older log command in a valid title" "fix: ##[warning]x"
GITHUB_ACTIONS=true t 1 "annotation on GitHub" "wip"$'\n'"::warning::x"
[ "$(printf '%s\n' "$out" | grep -c '^::')" = 1 ] && printf '%s\n' "$out" | grep -q '^::error title=PR title is not a semantic commit::'
t $? "the only workflow command is the error of the check" "feat: x"
if [ -e "$marker" ]; then
  fail=$((fail + 1)); echo "FAIL a title was evaluated: $marker exists"
else
  pass=$((pass + 1)); echo "ok   nothing was evaluated"
fi

echo
echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
