#!/usr/bin/env bash
# Version the release bot will compute after this PR is squash-merged.
# Run in a checkout with full history and tags.
#
# Usage: expected-version.sh --base REF --title TITLE [--head REF] [--prefix v]
# Builds, in a throwaway worktree, the base branch plus one squash commit the
# way GitHub squashes: subject = TITLE, body = the PR's commit subjects as
# '* ' bullets, then runs release/next-version.sh there. Prints key=value
# lines (version, bump, releasable, ...); version is empty if nothing is
# releasable. Fails if nothing is releasable and TITLE is not a conventional
# commit, as no version can be derived from it. The checkout is not changed.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../release/commits.sh
. "$here/../release/commits.sh"
base=""; title=""; head="HEAD^2"; prefix="v"
while [ $# -gt 0 ]; do
  case "$1" in
    --base) base="$2"; shift 2 ;;
    --title) title="$2"; shift 2 ;;
    --head) head="$2"; shift 2 ;;
    --prefix) prefix="$2"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
[ -n "$base" ] && [ -n "$title" ] || { echo "usage: expected-version.sh --base REF --title TITLE [--head REF] [--prefix v]" >&2; exit 2; }

git rev-parse --verify -q "$head^{commit}" >/dev/null \
  || { echo "head ref $head not found; run this on a pull_request checkout with fetch-depth: 0" >&2; exit 1; }
body="$(git log --reverse --no-merges --format='* %s' "$base..$head")"
msg="$title"
if [ -n "$body" ]; then msg="$title"$'\n\n'"$body"; fi

export GIT_AUTHOR_NAME=build-reuse GIT_AUTHOR_EMAIL=build-reuse@example.invalid
export GIT_COMMITTER_NAME=build-reuse GIT_COMMITTER_EMAIL=build-reuse@example.invalid
squash="$(git commit-tree "$base^{tree}" -p "$base" -m "$msg")"

tmp="$(mktemp -d)"
trap 'git worktree remove --force "$tmp" >/dev/null 2>&1 || true' EXIT
git worktree add -q --detach "$tmp" "$squash"
out="$(cd "$tmp" && "$here/../release/next-version.sh" --prefix "$prefix")"
if ! grep -q '^version=.' <<< "$out" \
  && ! { parse_cc "$title" "$CC_SUBJECT_RE" && is_known_type "$cc_type"; }; then
  echo "cannot compute a version: title '$title' is not a conventional commit (like 'fix: text') and no commit makes this releasable. Fix the title, or pass your own version to build-reuse/save, or save without one." >&2
  exit 1
fi
printf '%s\n' "$out"
