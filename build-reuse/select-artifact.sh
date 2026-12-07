#!/usr/bin/env bash
# Artifact selection for build-reuse/restore. Reads GitHub REST JSON on stdin.
#
#   select-artifact.sh candidates REPO_ID
#     stdin: response of GET /repos/{repo}/actions/artifacts?name=<key>
#     stdout: "<run id> <artifact id>" per usable artifact, newest first (at
#     most 5). Usable = not expired, produced by a run of this repository.
#
#   select-artifact.sh files-artifact RUN_ID
#     stdin: same listing for the '-files' name. stdout: id of the live
#     artifact that RUN_ID produced.
#
#   select-artifact.sh check-run REPO [--events E] [--workflow W] [--default-branch B]
#     stdin: response of GET /repos/{repo}/actions/runs/{id}
#     Accepts only a successful run of an allowed event (comma separated,
#     default pull_request) whose head repository is REPO (owner/name). With
#     --workflow, the run must come from that workflow file. A push run must
#     come from --default-branch (required when push is allowed). Pull requests
#     the run still lists must target --default-branch.
#
#   select-artifact.sh check-pulls REPO BRANCH DEFAULT_BRANCH
#     stdin: response of GET /repos/{repo}/pulls?head=owner:BRANCH&state=all
#     There must be a pull request from BRANCH and every one must target
#     DEFAULT_BRANCH. stdout: their numbers.
#
#   select-artifact.sh check-events
#     stdin: response of GET /repos/{repo}/issues/{number}/events (one page)
#     Rejects a pull request whose base was ever changed. stdout: page length.
#
#   select-artifact.sh check-marker TREE VERSION [--require-version]
#     stdin: build-reuse.json from the artifact. The tree must match. If the
#     marker has a version key, it must equal VERSION exactly. A marker without
#     one (verdict-only save) matches on tree alone, unless --require-version.
#
# Exit 0 = selected. Exit 1 = nothing usable; the reason is printed on stderr.
set -uo pipefail

die() { echo "$*" >&2; exit 1; }

api_error() { # input: describe an unexpected API response
  printf 'unexpected API response: %s' "$(printf '%s' "$1" | jq -r '.message // "not JSON"' 2>/dev/null || echo "not JSON")"
}

candidates() {
  local repo_id="${1:-}" input total live own
  [[ "$repo_id" =~ ^[0-9]+$ ]] || die "unexpected API response: repository id missing"
  input="$(cat)"
  printf '%s' "$input" | jq -e '.artifacts | type == "array"' >/dev/null 2>&1 || die "$(api_error "$input")"
  total="$(printf '%s' "$input" | jq '.artifacts | length')"
  [ "$total" -gt 0 ] || die "no artifact with this key"
  live="$(printf '%s' "$input" | jq '[.artifacts[] | select(.expired == false)] | length')"
  [ "$live" -gt 0 ] || die "artifact expired"
  own="$(printf '%s' "$input" | jq -r --argjson id "$repo_id" '
    [.artifacts[]
     | select(.expired == false)
     | select(.workflow_run.head_repository_id == $id and .workflow_run.repository_id == $id)]
    | sort_by(.created_at) | reverse | .[0:5][] | "\(.workflow_run.id) \(.id)"')"
  [ -n "$own" ] || die "artifact comes from another repository (fork)"
  printf '%s\n' "$own"
}

files_artifact() {
  local run="$1" input id
  input="$(cat)"
  printf '%s' "$input" | jq -e '.artifacts | type == "array"' >/dev/null 2>&1 || die "$(api_error "$input")"
  id="$(printf '%s' "$input" | jq -r --argjson run "$run" \
    '[.artifacts[] | select(.expired == false and .workflow_run.id == $run)][0].id // empty')"
  [ -n "$id" ] || die "saved output not found for run $run"
  printf '%s\n' "$id"
}

check_run() {
  local repo="$1" events="pull_request" workflow="" default_branch="" input
  shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --events) events="$2"; shift 2 ;;
      --workflow) workflow="$2"; shift 2 ;;
      --default-branch) default_branch="$2"; shift 2 ;;
      *) die "unknown argument: $1" ;;
    esac
  done
  input="$(cat)"
  printf '%s' "$input" | jq -e 'has("conclusion") and has("event")' >/dev/null 2>&1 || die "$(api_error "$input")"
  local conclusion event head path branch
  conclusion="$(printf '%s' "$input" | jq -r '.conclusion // "none"')"
  event="$(printf '%s' "$input" | jq -r '.event')"
  head="$(printf '%s' "$input" | jq -r '.head_repository.full_name // ""')"
  path="$(printf '%s' "$input" | jq -r '.path // ""')"
  branch="$(printf '%s' "$input" | jq -r '.head_branch // ""')"
  [ "$conclusion" = "success" ] || die "run did not succeed (conclusion: $conclusion)"
  case ",$events," in
    *",$event,"*) ;;
    *) die "run event is $event, expected $events" ;;
  esac
  [ "$(printf '%s' "$head" | tr '[:upper:]' '[:lower:]')" = "$(printf '%s' "$repo" | tr '[:upper:]' '[:lower:]')" ] \
    || die "run head repository is ${head:-unknown}, not $repo (fork)"
  if [ "$event" = push ] && { [ -z "$default_branch" ] || [ "$branch" != "$default_branch" ]; }; then
    die "push run is from branch ${branch:-unknown}, not the default branch"
  fi
  if [ -n "$workflow" ] && [ "${path%%@*}" != "${workflow#./}" ]; then
    die "run is from workflow ${path%%@*}, expected $workflow"
  fi
  if [[ "$event" == pull_request* ]] && printf '%s' "$input" \
    | jq -e --arg d "$default_branch" 'any(.pull_requests[]?; .base.ref != $d)' >/dev/null; then
    die "run belongs to a pull request into another branch than the default branch"
  fi
}

check_pulls() {
  local repo="$1" branch="$2" default="$3" input mine other
  input="$(cat)"
  printf '%s' "$input" | jq -e 'type == "array"' >/dev/null 2>&1 || die "$(api_error "$input")"
  [ "$(printf '%s' "$input" | jq length)" -lt 100 ] || die "too many pull requests from $branch to check"
  mine="$(printf '%s' "$input" | jq -c --arg repo "$repo" --arg branch "$branch" '
    [.[] | select(.head.ref == $branch
      and ((.head.repo.full_name // "") | ascii_downcase) == ($repo | ascii_downcase))]')"
  [ "$mine" != "[]" ] || die "no pull request found from branch $branch"
  other="$(printf '%s' "$mine" | jq -r --arg d "$default" \
    '[.[] | select(.base.ref != $d) | "#\(.number) into \(.base.ref)"] | join(", ")')"
  [ -z "$other" ] || die "pull request from $branch into another branch than $default: $other"
  printf '%s' "$mine" | jq -r '.[].number'
}

check_events() {
  local input
  input="$(cat)"
  printf '%s' "$input" | jq -e 'type == "array"' >/dev/null 2>&1 || die "$(api_error "$input")"
  printf '%s' "$input" | jq -e \
    'any(.[]; .event == "base_ref_changed" or .event == "automatic_base_change_succeeded") | not' >/dev/null \
    || die "its base branch was changed, so the run may have used another base"
  printf '%s' "$input" | jq length
}

check_marker() {
  local tree="$1" version="${2:-}" require=0 input m_tree m_version
  [ "${3:-}" = "--require-version" ] && require=1
  input="$(cat)"
  m_tree="$(printf '%s' "$input" | jq -r '.tree // empty' 2>/dev/null)" || m_tree=""
  [ -n "$m_tree" ] || die "marker unreadable or without tree"
  [ "$m_tree" = "$tree" ] || die "tree mismatch (saved $m_tree, here $tree)"
  if printf '%s' "$input" | jq -e 'has("version")' >/dev/null; then
    m_version="$(printf '%s' "$input" | jq -r '.version // ""')"
    [ "$m_version" = "$version" ] \
      || die "version mismatch (saved build has ${m_version:-none}, this run computes ${version:-none})"
  elif [ "$require" = 1 ]; then
    die "marker has no version, so its build cannot be reused"
  fi
}

case "${1:-}" in
  candidates) shift; candidates "$@" ;;
  files-artifact) shift; [ $# -ge 1 ] || die "usage: files-artifact RUN_ID"; files_artifact "$@" ;;
  check-run) shift; [ $# -ge 1 ] || die "usage: check-run REPO [options]"; check_run "$@" ;;
  check-pulls) shift; [ $# -ge 3 ] || die "usage: check-pulls REPO BRANCH DEFAULT_BRANCH"; check_pulls "$@" ;;
  check-events) check_events ;;
  check-marker) shift; [ $# -ge 1 ] || die "usage: check-marker TREE VERSION"; check_marker "$@" ;;
  *) die "usage: select-artifact.sh candidates|files-artifact|check-run|check-pulls|check-events|check-marker ..." ;;
esac
