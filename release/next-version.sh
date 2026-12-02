#!/usr/bin/env bash
# Compute the next stable version from conventional commits since the last
# stable tag. Run inside a git checkout with full history and tags.
#
# Usage: next-version.sh [--prefix v] [--changelog-file PATH] [--branch-ref REF]
# With --branch-ref, nothing is releasable unless HEAD is the tip of REF.
# Prints key=value lines: current_tag, current_version, bump, releasable,
# reason, version, tag, head_tagged. Exits 1 if the computed tag already
# exists on a commit that is not an ancestor of HEAD.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=commits.sh
. "$here/commits.sh"
# shellcheck source=changelog.sh
. "$here/changelog.sh"

prefix="v"
changelog_file=""
branch_ref=""
while [ $# -gt 0 ]; do
  case "$1" in
    --prefix) prefix="$2"; shift 2 ;;
    --changelog-file) changelog_file="$2"; shift 2 ;;
    --branch-ref) branch_ref="$2"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

STABLE_RE='^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'

# Stdin: tag names. Stdout: stable versions (prefix removed), newest first.
# Prerelease tags, floating tags and versions with leading zeros are ignored.
stable_versions() {
  local t v
  while read -r t; do
    v="${t#"$prefix"}"
    if [[ "$v" =~ $STABLE_RE ]]; then
      echo "$v"
    fi
  done | sort -t. -k1,1nr -k2,2nr -k3,3nr
}

emit() {
  printf 'current_tag=%s\ncurrent_version=%s\nbump=%s\nreleasable=%s\nreason=%s\nversion=%s\ntag=%s\nhead_tagged=%s\n' \
    "$cur_tag" "$cur" "$bump" "$releasable" "$reason" "$version" "$tag" "$head_tagged"
}

cur_tag=""; cur="0.0.0"; bump="none"; releasable="false"; reason=""; version=""; tag=""
head_tagged="false"

if [ -n "$changelog_file" ]; then : > "$changelog_file"; fi

if [ -n "$branch_ref" ]; then
  tip="$(git rev-parse --verify -q "${branch_ref}^{commit}")" \
    || { echo "unknown ref for --branch-ref: $branch_ref" >&2; exit 2; }
  if [ "$tip" != "$(git rev-parse HEAD)" ]; then
    reason="HEAD is not the tip of $branch_ref, releases only come from the tip"
    emit; exit 0
  fi
fi

head_version="$(git tag --points-at HEAD --list "${prefix}*" | stable_versions | sed -n 1p)"
if [ -n "$head_version" ]; then
  cur="$head_version"; cur_tag="${prefix}${head_version}"
  version="$cur"; tag="$cur_tag"; head_tagged="true"
  reason="HEAD is already tagged $cur_tag"
  emit; exit 0
fi

latest="$(git tag --merged HEAD --list "${prefix}*" | stable_versions | sed -n 1p)"
range="HEAD"
if [ -n "$latest" ]; then
  cur="$latest"; cur_tag="${prefix}${latest}"; range="${cur_tag}..HEAD"
fi

tsv="$(mktemp)"
commits_tsv "$range" > "$tsv"
level="$(bump_level < "$tsv")"
if [ -n "$changelog_file" ]; then render_changelog "$tsv" > "$changelog_file"; fi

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
  version="$major.$minor.$patch"; tag="${prefix}${version}"
  if git rev-parse -q --verify "refs/tags/$tag" > /dev/null; then
    echo "tag $tag already exists on a commit that is not an ancestor of HEAD; refusing to release $version" >&2
    exit 1
  fi
  releasable="true"
  reason="$bump bump from ${cur_tag:-the beginning}"
fi
emit
