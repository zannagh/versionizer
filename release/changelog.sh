#!/usr/bin/env bash
# Sourced helper: render a changelog grouped by type from a commits TSV file.

changelog_section() {
  local title="$1" file="$2" filter="$3" out
  out="$(awk -F'\t' "$filter"' {
    s = ($4 != "") ? "**" $4 "**: " : ""
    printf "- %s%s (%s)\n", s, $5, $1
  }' "$file")"
  [ -z "$out" ] && return 0
  printf '### %s\n\n%s\n\n' "$title" "$out"
}

render_changelog() {
  local file="$1"
  changelog_section "Breaking changes" "$file" '$3 == 1'
  changelog_section "Features" "$file" '$3 != 1 && $2 == "feat"'
  changelog_section "Fixes" "$file" '$3 != 1 && ($2 == "fix" || $2 == "perf")'
  changelog_section "Other" "$file" '$3 != 1 && $2 != "feat" && $2 != "fix" && $2 != "perf"'
}
