#!/usr/bin/env bash
# Usage: is-latest.sh PREFIX TAG
# Prints `true` if TAG is a stable version at least as high as every stable
# tag with PREFIX in the repository, else `false`. Run inside a checkout with tags.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=versions.sh
. "$here/versions.sh"

prefix="$1"; tag="$2"
version="${tag#"$prefix"}"
if ! [[ "$version" =~ $STABLE_RE ]]; then
  echo false; exit 0
fi
top="$({ git tag --list "${prefix}*"; echo "$tag"; } | stable_versions "$prefix" | sed -n 1p)"
if [ "$top" = "$version" ]; then echo true; else echo false; fi
