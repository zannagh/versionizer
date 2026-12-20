#!/usr/bin/env bash
# Sourced helper: parse conventional commits into TSV records.
# Record: sha<TAB>type<TAB>breaking(0|1)<TAB>scope<TAB>description
#
# Counted as commits: the subject of every non-merge commit; for merge
# commits the first non-empty body line if it is a conventional commit (GitHub
# puts the PR title there), else the subject; plus unindented `* type: text`
# body bullets with a known type in non-merge commits (squash merges).
# A breaking change is `!` in the subject/bullet, or a BREAKING CHANGE: /
# BREAKING-CHANGE: line at the start of a line in the footer (the last
# paragraph once trailing trailer-only and dashes-only paragraphs are dropped).

CC_SUBJECT_RE='^([a-zA-Z]+)(\(([^)]*)\))?(!)?:[[:space:]]+(.+)$'
CC_BULLET_RE='^\*[[:space:]]+([a-zA-Z]+)(\(([^)]*)\))?(!)?:[[:space:]]+(.+)$'

# parse_cc TEXT REGEX: sets cc_type, cc_scope, cc_breaking, cc_desc.
parse_cc() {
  [[ "$1" =~ $2 ]] || return 1
  cc_type="$(printf '%s' "${BASH_REMATCH[1]}" | tr '[:upper:]' '[:lower:]')"
  cc_scope="${BASH_REMATCH[3]}"
  cc_desc="${BASH_REMATCH[5]}"
  cc_breaking=0
  if [ -n "${BASH_REMATCH[4]}" ]; then cc_breaking=1; fi
  return 0
}

# The commit types the release scripts know, space separated. The pull request
# title check (check-pr-title) allows exactly these by default.
CC_KNOWN_TYPES='feat fix perf refactor chore ci docs build test style revert'

is_known_type() {
  case "$1" in
    '' | *[!a-z]*) return 1 ;;
  esac
  case " $CC_KNOWN_TYPES " in
    *" $1 "*) return 0 ;;
  esac
  return 1
}

# True if the footer of the body has a BREAKING CHANGE line. The footer is
# the last paragraph that is not only git trailers (Key-Name: value) or dashes.
has_breaking_footer() {
  printf '%s\n' "$1" | awk '
    BEGIN { RS = "" }
    { p[NR] = $0 }
    END {
      for (i = NR; i >= 1; i--) {
        n = split(p[i], L, "\n"); only = 1
        for (j = 1; j <= n; j++) {
          if (L[j] ~ /^BREAKING[ -]CHANGE:/) { only = 0 }
          else if (!(L[j] ~ /^[A-Za-z][A-Za-z0-9-]*: / || L[j] ~ /^-+$/)) { only = 0 }
        }
        if (!only) { print p[i]; exit }
      }
    }' | grep -E '^BREAKING[ -]CHANGE:' > /dev/null
}

print_record() { # sha type breaking scope desc
  printf '%s\t%s\t%s\t%s\t%s\n' "${1:0:7}" "$2" "$3" "$4" "$5"
}

subject_record() { # sha subject body is_merge
  local sha="$1" subj="$2" body="$3" is_merge="$4" first
  cc_type="other"; cc_scope=""; cc_breaking=0; cc_desc="$subj"
  if [ "$is_merge" = 1 ]; then
    first="$(printf '%s\n' "$body" | sed -n '/[^[:space:]]/{p;q;}')"
    if ! parse_cc "$first" "$CC_SUBJECT_RE" && ! parse_cc "$subj" "$CC_SUBJECT_RE"; then
      return 0
    fi
  else
    parse_cc "$subj" "$CC_SUBJECT_RE" || true
  fi
  if has_breaking_footer "$body"; then cc_breaking=1; fi
  print_record "$sha" "$cc_type" "$cc_breaking" "$cc_scope" "$cc_desc"
}

bullet_records() { # sha body
  local line
  while IFS= read -r line; do
    if parse_cc "$line" "$CC_BULLET_RE" && is_known_type "$cc_type"; then
      print_record "$1" "$cc_type" "$cc_breaking" "$cc_scope" "$cc_desc"
    fi
  done <<< "$2"
}

commits_tsv() {
  local range="${1:-HEAD}" rec sha rest parents subj body is_merge
  while IFS= read -r -d $'\x1e' rec; do
    rec="${rec#"${rec%%[![:space:]]*}"}"
    if [ -z "$rec" ]; then continue; fi
    sha="${rec%%$'\x1f'*}"; rest="${rec#*$'\x1f'}"
    parents="${rest%%$'\x1f'*}"; rest="${rest#*$'\x1f'}"
    subj="${rest%%$'\x1f'*}"; body="${rest#*$'\x1f'}"
    is_merge=0
    if [[ "$parents" == *" "* ]]; then is_merge=1; fi
    subject_record "$sha" "$subj" "$body" "$is_merge"
    if [ "$is_merge" = 0 ]; then bullet_records "$sha" "$body"; fi
  done < <(git log --format='%H%x1f%P%x1f%s%x1f%b%x1e' "$range")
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
    if [ "$breaking" = "1" ]; then l=3; fi
    if [ "$l" -gt "$level" ]; then level="$l"; fi
  done
  echo "$level"
}
