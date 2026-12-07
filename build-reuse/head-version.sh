#!/usr/bin/env bash
# Prints the version the release bot assigns to HEAD (the tag on HEAD, or the
# next version), or nothing if it assigns none. Like the bot, nothing is
# releasable unless HEAD is the tip of origin/<default branch>.
# Needs full history and tags.
# Usage: head-version.sh [PREFIX] [DEFAULT_BRANCH]   (prefix default v)
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
args=(--prefix "${1:-v}")
if [ -n "${2:-}" ]; then args+=(--branch-ref "origin/$2"); fi
"$here/../release/next-version.sh" "${args[@]}" | sed -n 's/^version=//p'
