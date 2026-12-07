# shellcheck shell=bash
# Sourced by restore.sh and find-job.sh, after cleanup-lib.sh (cleanup_api).

# list_jobs URL ERRFILE: every job of a run (all pages) as one JSON array.
# Fails on an API error (curl's stderr in ERRFILE), an unexpected response or
# more than 20 pages.
list_jobs() {
  local page body count all='[]'
  : > "$2"
  for ((page = 1; page <= 20; page++)); do
    body="$(cleanup_api -G --data-urlencode filter=latest --data-urlencode per_page=100 \
      --data-urlencode "page=$page" "$1" 2>"$2")" || return 1
    count="$(printf '%s' "$body" | jq -e '.jobs | if type == "array" then length else error("no jobs") end' 2>/dev/null)" \
      || return 1
    all="$(printf '%s\n%s\n' "$all" "$body" | jq -s '.[0] + .[1].jobs')" || return 1
    if [ "$count" -lt 100 ]; then
      printf '%s' "$all"
      return 0
    fi
  done
  return 1
}
