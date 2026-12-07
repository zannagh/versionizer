#!/usr/bin/env bash
# Checks that the commit a saving run ran for really leads to the tree of HEAD,
# so a run cannot hand in a marker keyed to somebody else's code.
#
# Usage: check-head.sh EVENT HEAD_SHA   (run in the checked out repository)
#   pull_request*  merging HEAD_SHA into HEAD^1 must give exactly HEAD's tree
#   other events   HEAD_SHA's tree must be HEAD's tree
# Fetches HEAD_SHA from origin if it is missing. Needs full history
# (fetch-depth: 0) and git 2.38 or newer.
# Exit 0 = accepted. Exit 1 = rejected; the reason is printed on stderr.
set -uo pipefail

die() { echo "$*" >&2; exit 1; }

event="${1:-}"; sha="${2:-}"
[[ "$sha" =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]] || die "run has no usable head_sha"
tree="$(git rev-parse --verify -q 'HEAD^{tree}')" || die "cannot read the tree of HEAD"
if ! git cat-file -e "$sha^{commit}" 2>/dev/null; then
  git fetch -q --no-tags --no-write-fetch-head origin "$sha" >/dev/null 2>&1 \
    || die "cannot fetch head commit $sha from origin"
  git cat-file -e "$sha^{commit}" 2>/dev/null || die "head commit $sha is not a commit"
fi

case "$event" in
  pull_request*)
    git rev-parse --verify -q 'HEAD^1' >/dev/null \
      || die "HEAD has no parent here; check out with fetch-depth: 0"
    merged="$(git merge-tree --write-tree 'HEAD^1' "$sha" 2>/dev/null)" \
      || die "head commit $sha does not merge cleanly into HEAD^1 (conflict, or history missing: use fetch-depth: 0)"
    [ "${merged%%$'\n'*}" = "$tree" ] \
      || die "merging head commit $sha into HEAD^1 does not give the tree of HEAD"
    ;;
  *)
    [ "$(git rev-parse --verify -q "$sha^{tree}")" = "$tree" ] \
      || die "head commit $sha of the $event run has a different tree than HEAD"
    ;;
esac
