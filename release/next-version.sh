#!/usr/bin/env bash
# Compute the next stable version from conventional commits since the last
# stable tag. Run inside a git checkout with full history and tags.
#
# Usage: next-version.sh [--prefix v] [--changelog-file PATH]
# Prints key=value lines: current_tag, current_version, bump, releasable,
# reason, version, tag.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=commits.sh
. "$here/commits.sh"
# shellcheck source=changelog.sh
. "$here/changelog.sh"

prefix="v"
changelog_file=""
while [ $# -gt 0 ]; do
  case "$1" in
    --prefix) prefix="$2"; shift 2 ;;
    --changelog-file) changelog_file="$2"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

# Stable tags (prefix + X.Y.Z) reachable from the given ref, newest first.
stable_tags() {
  local ref="$1" t v
  git tag --merged "$ref" --list "${prefix}*" | while read -r t; do
    v="${t#"$prefix"}"
    if [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      echo "$v"
    fi
  done | sort -t. -k1,1nr -k2,2nr -k3,3nr
}

emit() {
  printf 'current_tag=%s\ncurrent_version=%s\nbump=%s\nreleasable=%s\nreason=%s\nversion=%s\ntag=%s\n' \
    "$cur_tag" "$cur" "$bump" "$releasable" "$reason" "$version" "$tag"
}

cur_tag=""; cur="0.0.0"; bump="none"; releasable="false"; reason=""; version=""; tag=""

head_tag="$(git tag --points-at HEAD --list "${prefix}*" | while read -r t; do
  [[ "${t#"$prefix"}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && echo "$t"
done | head -n1)"
if [ -n "$head_tag" ]; then
  cur_tag="$head_tag"; cur="${head_tag#"$prefix"}"
  version="$cur"; tag="$head_tag"
  reason="HEAD is already tagged $head_tag"
  emit; exit 0
fi

latest="$(stable_tags HEAD | head -n1)"
range="HEAD"
if [ -n "$latest" ]; then
  cur="$latest"; cur_tag="${prefix}${latest}"; range="${cur_tag}..HEAD"
fi

tsv="$(mktemp)"
commits_tsv "$range" > "$tsv"
level="$(bump_level < "$tsv")"
[ -n "$changelog_file" ] && render_changelog "$tsv" > "$changelog_file"

IFS=. read -r major minor patch <<< "$cur"
if [ "$level" = 3 ] && [ "$major" = 0 ]; then
  level=2
fi
case "$level" in
  3) bump="major"; major=$((major + 1)); minor=0; patch=0 ;;
  2) bump="minor"; minor=$((minor + 1)); patch=0 ;;
  1) bump="patch"; patch=$((patch + 1)) ;;
esac

if [ "$bump" = "none" ]; then
  reason="no releasable commits (feat, fix, perf or breaking) since ${cur_tag:-the beginning}"
else
  releasable="true"; version="$major.$minor.$patch"; tag="${prefix}${version}"
  reason="$bump bump from ${cur_tag:-the beginning}"
fi
emit
