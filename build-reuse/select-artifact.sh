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
#                      [--any-conclusion]
#     stdin: response of GET /repos/{repo}/actions/runs/{id}
#     Accepts only a successful run (any with --any-conclusion) of an allowed event (comma separated,
#     default pull_request) whose head repository is REPO (owner/name). With
#     --workflow, the run must come from that workflow file. A push run must
#     come from --default-branch (required when push is allowed). Pull requests
#     the run still lists must target --default-branch.
#
#   select-artifact.sh check-conclusion
#     stdin: the same run. It must have concluded success.
#
#   select-artifact.sh check-job JOB_ID NAME
#     stdin: array of the jobs of the run's latest attempt. The job with JOB_ID
#     or, if none has it (empty, or a re-run), every job named exactly NAME
#     must have concluded success.
#
#   select-artifact.sh check-pulls DEFAULT_BRANCH [--allow-empty | --head SHA REPO]
#     stdin: response of GET /repos/{repo}/commits/{head sha}/pulls (with
#     --head), or of GET /repos/{repo}/pulls?head=owner:branch&state=all (with
#     --allow-empty). --head keeps only pull requests whose head is SHA in REPO,
#     so one that merely contains the commit (stacked on it) is ignored. Every
#     remaining pull request must target DEFAULT_BRANCH; without --allow-empty
#     there must be one. stdout: their numbers.
#
#   select-artifact.sh check-events [RUN_CREATED_AT]
#     stdin: response of GET /repos/{repo}/issues/{number}/events (one page)
#     Rejects a pull request whose base was changed, unless the run was created
#     at least 60 seconds after the change (a run keeps the base it was triggered
#     with, and is created a little later). An unknown time rejects. stdout: page
#     length.
#
#   select-artifact.sh check-tree TREE
#     stdin: build-reuse.json. The tree must match.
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

check_conclusion() {
  local conclusion
  conclusion="$(jq -r '.conclusion // "none"')"
  [ "$conclusion" = "success" ] || die "run did not succeed (conclusion: $conclusion)"
}

check_job() {
  local input found state
  input="$(cat)"
  found="$(printf '%s' "$input" | jq -c --arg id "$1" --arg name "$2" '
    [.[] | select($id != "" and (.id | tostring) == $id)] as $byid
    | if ($byid | length) > 0 then $byid else [.[] | select(.name == $name)] end' 2>/dev/null)" \
    || die "unexpected API response for the jobs"
  [ "$(printf '%s' "$found" | jq length)" -gt 0 ] || die "save job '$2' not found in the run"
  state="$(printf '%s' "$found" | jq -r \
    '[.[] | select(.conclusion != "success") | .conclusion // .status // "unknown"][0] // empty')"
  [ -z "$state" ] || die "save job '$2' did not succeed ($state)"
}

check_run() {
  local repo="$1" events="pull_request" workflow="" default_branch="" any="" input
  shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --events) events="$2"; shift 2 ;;
      --workflow) workflow="$2"; shift 2 ;;
      --default-branch) default_branch="$2"; shift 2 ;;
      --any-conclusion) any=1; shift ;;
      *) die "unknown argument: $1" ;;
    esac
  done
  input="$(cat)"
  printf '%s' "$input" | jq -e 'has("conclusion") and has("event")' >/dev/null 2>&1 || die "$(api_error "$input")"
  local event head path branch
  event="$(printf '%s' "$input" | jq -r '.event')"
  head="$(printf '%s' "$input" | jq -r '.head_repository.full_name // ""')"
  path="$(printf '%s' "$input" | jq -r '.path // ""')"
  branch="$(printf '%s' "$input" | jq -r '.head_branch // ""')"
  [ -n "$any" ] || printf '%s' "$input" | check_conclusion || exit 1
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
  local default="$1" mode="${2:-}" sha="${3:-}" repo="${4:-}" input other
  input="$(cat)"
  printf '%s' "$input" | jq -e 'type == "array"' >/dev/null 2>&1 || die "$(api_error "$input")"
  [ "$(printf '%s' "$input" | jq length)" -lt 100 ] || die "too many pull requests to check"
  if [ "$mode" = --head ]; then
    [ -n "$sha" ] && [ -n "$repo" ] || die "usage: check-pulls DEFAULT_BRANCH --head SHA REPO"
    input="$(printf '%s' "$input" | jq -c --arg sha "$sha" --arg repo "$repo" '
      [.[] | select(.head.sha == $sha
        and ((.head.repo.full_name // "") | ascii_downcase) == ($repo | ascii_downcase))]')" \
      || die "unexpected API response for the pull requests"
  fi
  [ "$mode" = --allow-empty ] || [ "$(printf '%s' "$input" | jq length)" -gt 0 ] \
    || die "no pull request found for the head commit"
  other="$(printf '%s' "$input" | jq -r --arg d "$default" \
    '[.[] | select(.base.ref != $d) | "#\(.number) into \(.base.ref)"] | join(", ")')"
  [ -z "$other" ] || die "pull request into another branch than $default: $other"
  printf '%s' "$input" | jq -r '.[].number'
}

check_events() { # [RUN_CREATED_AT]
  local input
  input="$(cat)"
  printf '%s' "$input" | jq -e 'type == "array"' >/dev/null 2>&1 || die "$(api_error "$input")"
  printf '%s' "$input" | jq -e --arg run "${1:-}" '
    [.[] | select(.event == "base_ref_changed" or .event == "automatic_base_change_succeeded")]
    | all(.[]; (.created_at | fromdateiso8601) + 60 <= ($run | fromdateiso8601))' >/dev/null 2>&1 \
    || die "its base branch was changed, so the run may have used another base"
  printf '%s' "$input" | jq length
}

check_tree() { # TREE, marker on stdin
  local m_tree
  m_tree="$(jq -r '.tree // empty' 2>/dev/null)" || m_tree=""
  [ -n "$m_tree" ] || die "marker unreadable or without tree"
  [ "$m_tree" = "$1" ] || die "tree mismatch (saved $m_tree, here $1)"
}

check_marker() {
  local tree="$1" version="${2:-}" require=0 input m_version
  [ "${3:-}" = "--require-version" ] && require=1
  input="$(cat)"
  printf '%s' "$input" | check_tree "$tree" || exit 1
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
  check-conclusion) check_conclusion ;;
  check-job) shift; [ $# -ge 2 ] || die "usage: check-job JOB_ID NAME"; check_job "$@" ;;
  check-pulls) shift; [ $# -ge 1 ] || die "usage: check-pulls DEFAULT_BRANCH [--allow-empty | --head SHA REPO]"; check_pulls "$@" ;;
  check-tree) shift; [ $# -ge 1 ] || die "usage: check-tree TREE"; check_tree "$@" ;;
  check-events) shift; check_events "$@" ;;
  check-marker) shift; [ $# -ge 1 ] || die "usage: check-marker TREE VERSION"; check_marker "$@" ;;
  *) die "usage: select-artifact.sh candidates|files-artifact|check-run|check-conclusion|check-job|check-pulls|check-events|check-tree|check-marker ..." ;;
esac
