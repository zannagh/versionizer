#!/usr/bin/env bash
# Sourced helper: stable version handling shared by the release scripts.

STABLE_RE='^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'

# stable_versions PREFIX; stdin: tag names. Stdout: stable versions (prefix
# removed), newest first. Prerelease tags, floating tags and versions with
# leading zeros are ignored.
stable_versions() {
  local t v
  while read -r t; do
    v="${t#"$1"}"
    if [[ "$v" =~ $STABLE_RE ]]; then
      echo "$v"
    fi
  done | sort -t. -k1,1nr -k2,2nr -k3,3nr
}
