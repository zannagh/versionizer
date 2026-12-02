#!/usr/bin/env bash
# Resolve the release mode. Usage: read-mode.sh [INPUT_MODE] [CONFIG_FILE]
# Order: explicit input, then `mode:` in the config file, then dry-run.
set -euo pipefail

mode="${1:-}"
file="${2:-.github/versionizer.yml}"

if [ -z "$mode" ] && [ -f "$file" ]; then
  mode="$(sed -nE 's/^mode:[[:space:]]*["'\'']?([A-Za-z-]+)["'\'']?[[:space:]]*(#.*)?$/\1/p' "$file" | head -n1)"
fi
mode="$(printf '%s' "${mode:-dry-run}" | tr '[:upper:]' '[:lower:]')"

case "$mode" in
  dry-run | release | off) echo "$mode" ;;
  *) echo "invalid mode '$mode' (expected dry-run, release or off)" >&2; exit 1 ;;
esac
