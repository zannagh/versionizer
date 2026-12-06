#!/usr/bin/env bash
# Artifact selection for build-reuse/restore. Reads GitHub REST JSON on stdin.
#
#   select-artifact.sh candidates REPO_ID
#     stdin: response of GET /repos/{repo}/actions/artifacts?name=<key>
#     stdout: run ids of usable artifacts, newest first (at most 5).
#     Usable = not expired, produced by a run of this repository (REPO_ID).
#
#   select-artifact.sh check-run REPO [EVENTS]
#     stdin: response of GET /repos/{repo}/actions/runs/{id}
#     Accepts only a successful run of an allowed event (comma separated,
#     default pull_request) whose head repository is REPO (owner/name).
#
#   select-artifact.sh check-marker TREE VERSION
#     stdin: build-reuse.json from the artifact. The tree must match. If the
#     marker records a version, it must equal VERSION (the one computed here);
#     a marker without a version (verdict-only save) matches on tree alone.
#
# Exit 0 = selected. Exit 1 = nothing usable; the reason is printed on stderr.
set -uo pipefail

die() { echo "$*" >&2; exit 1; }

candidates() {
  local repo_id="$1" input
  input="$(cat)"
  printf '%s' "$input" | jq -e '.artifacts | type == "array"' >/dev/null 2>&1 \
    || die "unexpected API response: $(printf '%s' "$input" | jq -r '.message // "not JSON"' 2>/dev/null || echo "not JSON")"
  local total live own
  total="$(printf '%s' "$input" | jq '.artifacts | length')"
  [ "$total" -gt 0 ] || die "no artifact with this key"
  live="$(printf '%s' "$input" | jq '[.artifacts[] | select(.expired == false)] | length')"
  [ "$live" -gt 0 ] || die "artifact expired"
  own="$(printf '%s' "$input" | jq -r --argjson id "$repo_id" '
    [.artifacts[]
     | select(.expired == false)
     | select(.workflow_run.head_repository_id == $id and .workflow_run.repository_id == $id)]
    | sort_by(.created_at) | reverse | .[0:5][] | .workflow_run.id')"
  [ -n "$own" ] || die "artifact comes from another repository (fork)"
  printf '%s\n' "$own"
}

check_run() {
  local repo="$1" events="${2:-pull_request}" input
  input="$(cat)"
  printf '%s' "$input" | jq -e 'has("conclusion") and has("event")' >/dev/null 2>&1 \
    || die "unexpected API response: $(printf '%s' "$input" | jq -r '.message // "not JSON"' 2>/dev/null || echo "not JSON")"
  local conclusion event head
  conclusion="$(printf '%s' "$input" | jq -r '.conclusion // "none"')"
  event="$(printf '%s' "$input" | jq -r '.event')"
  head="$(printf '%s' "$input" | jq -r '.head_repository.full_name // ""')"
  [ "$conclusion" = "success" ] || die "run did not succeed (conclusion: $conclusion)"
  case ",$events," in
    *",$event,"*) ;;
    *) die "run event is $event, expected $events" ;;
  esac
  [ "$(printf '%s' "$head" | tr '[:upper:]' '[:lower:]')" = "$(printf '%s' "$repo" | tr '[:upper:]' '[:lower:]')" ] \
    || die "run head repository is ${head:-unknown}, not $repo (fork)"
}

check_marker() {
  local tree="$1" version="${2:-}" input m_tree m_version
  input="$(cat)"
  m_tree="$(printf '%s' "$input" | jq -r '.tree // empty' 2>/dev/null)" || m_tree=""
  [ -n "$m_tree" ] || die "marker unreadable or without tree"
  m_version="$(printf '%s' "$input" | jq -r '.version // empty')"
  [ "$m_tree" = "$tree" ] || die "tree mismatch (saved $m_tree, here $tree)"
  if [ -n "$m_version" ] && [ "$m_version" != "$version" ]; then
    die "version mismatch (saved build has $m_version, this run computes ${version:-none})"
  fi
}

case "${1:-}" in
  check-marker) shift; [ $# -ge 1 ] || die "usage: check-marker TREE VERSION"; check_marker "$@" ;;
  candidates) shift; [ $# -ge 1 ] || die "usage: candidates REPO_ID"; candidates "$@" ;;
  check-run) shift; [ $# -ge 1 ] || die "usage: check-run REPO [EVENTS]"; check_run "$@" ;;
  *) die "usage: select-artifact.sh candidates REPO_ID | check-run REPO [EVENTS]" ;;
esac
