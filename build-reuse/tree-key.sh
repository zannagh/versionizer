#!/usr/bin/env bash
# Prints "<name>-<tree sha of HEAD>" for the checkout in the current directory.
# Usage: tree-key.sh [NAME]   (default name: build)
set -euo pipefail
tree="$(git rev-parse 'HEAD^{tree}')"
printf '%s-%s\n' "${1:-build}" "$tree"
