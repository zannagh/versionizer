#!/usr/bin/env bash
# Check that a pull request title is a conventional commit the release scripts
# understand: type(optional-scope)!: subject
#
# Usage: check-title.sh --title TITLE [--types "feat fix ..."]
#          [--require-scope true|false] [--max-length N]
# --types: allowed types, separated by spaces, commas or newlines. Default:
#   CC_KNOWN_TYPES from release/commits.sh, the types the version calculation
#   knows. The title is parsed with the same CC_SUBJECT_RE.
# --max-length: longest allowed title in characters, 0 turns the check off.
# Prints key=value lines (type, scope, breaking, bump) and exits 0 if the title
# is fine. Exits 1 with the reason and the expected form if it is not, 2 on a
# usage error. The title is only ever compared and printed, never evaluated.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../release/commits.sh
. "$here/../release/commits.sh"

title=""; types=""; require_scope="false"; max_length="72"
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || { echo "missing value for $1" >&2; exit 2; }
  case "$1" in
    --title) title="$2"; shift 2 ;;
    --types) types="$2"; shift 2 ;;
    --require-scope) require_scope="$2"; shift 2 ;;
    --max-length) max_length="$2"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

usage_error() {
  echo "check-pr-title: $1" >&2
  if [ "${GITHUB_ACTIONS:-}" = "true" ]; then echo "::error title=PR title check::$1"; fi
  exit 2
}

case "$require_scope" in
  true | false) ;;
  *) usage_error "require-scope must be true or false" ;;
esac
case "$max_length" in
  '' | *[!0-9]*) usage_error "max-length must be a whole number, 0 turns the limit off" ;;
esac

allowed=""
set -f # split on spaces, but a * in the list must not turn into file names
for t in $(printf '%s' "${types:-$CC_KNOWN_TYPES}" | tr ',\n\r\t' '    ' | tr '[:upper:]' '[:lower:]'); do
  case "$t" in
    *[!a-z]*) usage_error "types may only contain letters, separated by spaces or commas" ;;
  esac
  allowed="$allowed $t"
done
set +f
allowed="${allowed# }"
[ -n "$allowed" ] || usage_error "types is empty"

# One line, so that a title can never start a line of its own in the log, and
# no "##[", so that it cannot form a log command of the older kind in mid-line.
shown="$(printf '%s' "$title" | tr '\n\r' '  ')"
log_command='##['
shown="${shown//"$log_command"/## [}"

reject() {
  {
    echo "Pull request title is not a semantic commit: $1"
    echo "  Title:    $shown"
    echo "  Expected: type(optional-scope)!: subject"
    echo "  Example:  fix(parser): handle empty input"
    echo "  Types:    ${allowed// /, }"
    echo "  A ! before the colon marks a breaking change."
  } >&2
  if [ "${GITHUB_ACTIONS:-}" = "true" ]; then
    echo "::error title=PR title is not a semantic commit::$1. Expected: type(optional-scope)!: subject, with one of the types ${allowed// /, }"
  fi
  exit 1
}

[ -n "$title" ] || reject "the title is empty"
case "$title" in
  *$'\n'* | *$'\r'*) reject "the title has more than one line" ;;
esac
parse_cc "$title" "$CC_SUBJECT_RE" \
  || reject "it does not have the form type(optional-scope)!: subject"
case " $allowed " in
  *" $cc_type "*) ;;
  *) reject "the type '$cc_type' is not allowed" ;;
esac
if [ -n "${BASH_REMATCH[2]}" ] && [ -z "${cc_scope//[[:space:]]/}" ]; then
  reject "the scope is empty, leave out the brackets or name a scope"
fi
if [ "$require_scope" = "true" ] && [ -z "$cc_scope" ]; then
  reject "a scope is required, like $cc_type(scope): subject"
fi
case "$cc_desc" in
  *[![:space:]]*) ;;
  *) reject "the subject is empty" ;;
esac
# Characters and not bytes, whatever the locale: the continuation bytes of
# UTF-8 are left out of the count.
length=$(($(printf '%s' "$title" | LC_ALL=C tr -d '\200-\277' | wc -c)))
if [ "$max_length" -gt 0 ] && [ "$length" -gt "$max_length" ]; then
  reject "it has $length characters, the limit is $max_length"
fi

level="$(printf 'title\t%s\t%s\t\t\n' "$cc_type" "$cc_breaking" | bump_level)"
bump="none"
case "$level" in
  3) bump="major" ;;
  2) bump="minor" ;;
  1) bump="patch" ;;
esac
printf 'type=%s\nscope=%s\nbreaking=%s\nbump=%s\n' "$cc_type" "$cc_scope" "$cc_breaking" "$bump"
