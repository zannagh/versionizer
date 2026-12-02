#!/usr/bin/env bash
# Print the floating major tag (for example v3) that TAG may move, or nothing.
# Usage: major-tag.sh TAG   (run in a checkout that has all tags)
# The floating tag is derived from TAG's own major, and only returned when TAG
# is the highest stable tag of that major, so a rerun or an older release
# never moves it back. The reason for printing nothing goes to stderr.
set -euo pipefail

tag="${1:?usage: major-tag.sh TAG}"
re='^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'

if [[ ! "$tag" =~ $re ]]; then
  echo "$tag is not a stable vX.Y.Z tag, no floating tag to move" >&2
  exit 0
fi
major="${BASH_REMATCH[1]}"

top="$(git tag --list "v${major}.*" | { grep -E "$re" || true; } \
  | sed 's/^v//' | sort -t. -k2,2nr -k3,3nr | sed -n 1p)"
if [ "v$top" != "$tag" ]; then
  echo "$tag is not the highest v$major release (v$top is), leaving v$major alone" >&2
  exit 0
fi
echo "v$major"
