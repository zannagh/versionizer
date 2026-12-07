#!/usr/bin/env bash
# Sourced by restore.sh and cleanup-superseded.sh: artifact deletion that never
# fails the job. Env: API REPO GH_TOKEN
cleanup_warned=""

cleanup_line() { printf '%s' "$1" | tr '\r\n' '  '; }

cleanup_api() {
  curl -fsS --max-time 30 -H "Authorization: Bearer $GH_TOKEN" -H "Accept: application/vnd.github+json" "$@"
}

# cleanup_failed WHAT ERRFILE: ERRFILE holds curl's stderr. A 403 warns once.
cleanup_failed() {
  if ! grep -q 'error: 403' "$2"; then
    echo "::notice title=build-reuse::$(cleanup_line "$1 failed ($(head -c 200 "$2")). Artifacts left behind stay until they expire.")"
    return 0
  fi
  [ -n "$cleanup_warned" ] || echo "::warning title=build-reuse::$(cleanup_line "$1") was refused (HTTP 403). Add 'actions: write' to the permissions of this job (or the API rate limit is used up). Artifacts stay until they expire."
  cleanup_warned=1
}

delete_artifacts() { # ID...
  local id err
  err="$(mktemp)"
  for id in "$@"; do
    if cleanup_api -X DELETE "$API/repos/$REPO/actions/artifacts/$id" >/dev/null 2>"$err"; then
      echo "Deleted artifact $id"
    else
      cleanup_failed "Deleting artifact $id" "$err"
    fi
  done
}
