#!/usr/bin/env bash
# Prints the version the release bot assigns to HEAD (the tag on HEAD, or the
# next version), or nothing if HEAD is not releasable. Needs full history and tags.
# Usage: head-version.sh [PREFIX]   (default v)
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
"$here/../release/next-version.sh" --prefix "${1:-v}" | sed -n 's/^version=//p'
