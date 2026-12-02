#!/usr/bin/env bash
# Sourced helper: parse conventional commits into TSV records.
# Record: sha<TAB>type<TAB>breaking(0|1)<TAB>scope<TAB>description

commits_tsv() {
  local range="${1:-HEAD}"
  local re='^([a-zA-Z]+)(\(([^)]*)\))?(!)?:[[:space:]]+(.+)$'
  local rec sha rest subj body type scope breaking desc
  while IFS= read -r -d $'\x1e' rec; do
    rec="${rec#"${rec%%[![:space:]]*}"}"
    [ -z "$rec" ] && continue
    sha="${rec%%$'\x1f'*}"
    rest="${rec#*$'\x1f'}"
    subj="${rest%%$'\x1f'*}"
    body="${rest#*$'\x1f'}"
    type="other"; scope=""; breaking=0; desc="$subj"
    if [[ "$subj" =~ $re ]]; then
      type="$(printf '%s' "${BASH_REMATCH[1]}" | tr '[:upper:]' '[:lower:]')"
      scope="${BASH_REMATCH[3]}"
      desc="${BASH_REMATCH[5]}"
      [ -n "${BASH_REMATCH[4]}" ] && breaking=1
    fi
    if printf '%s\n' "$body" | grep -qE '^BREAKING[ -]CHANGE:'; then
      breaking=1
    fi
    printf '%s\t%s\t%s\t%s\t%s\n' "${sha:0:7}" "$type" "$breaking" "$scope" "$desc"
  done < <(git log --no-merges --format='%H%x1f%s%x1f%b%x1e' "$range")
}

# Highest bump level in a TSV stream: 0 none, 1 patch, 2 minor, 3 major.
bump_level() {
  local level=0 sha type breaking scope desc l
  while IFS=$'\t' read -r sha type breaking scope desc; do
    l=0
    case "$type" in
      feat) l=2 ;;
      fix | perf) l=1 ;;
    esac
    [ "$breaking" = "1" ] && l=3
    [ "$l" -gt "$level" ] && level="$l"
  done
  echo "$level"
}
