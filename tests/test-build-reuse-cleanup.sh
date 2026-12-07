#!/usr/bin/env bash
# Tests artifact deletion by build-reuse/restore.sh and cleanup-superseded.sh
# against a stubbed GitHub API (build-reuse-harness.sh). Needs zip, unzip, jq.
# Usage: tests/test-build-reuse-cleanup.sh [WORKDIR]
set -uo pipefail

# shellcheck source=tests/build-reuse-harness.sh
. "$(dirname "${BASH_SOURCE[0]}")/build-reuse-harness.sh"

deleted() { sort -n "$STUB/deleted" 2>/dev/null | tr '\n' ' ' | sed 's/ $//'; }
want_deleted() { # name ids
  [ "$(deleted)" = "$2" ] && ok "$1" || bad "$1" "want deleted '$2', got '$(deleted)' ($log)"
}
has() { [[ "$log" == *"$2"* ]] && ok "$1" || bad "$1" "no '$2' in: $log"; }
lacks() { [[ "$log" != *"$2"* ]] && ok "$1" || bad "$1" "unexpected '$2' in: $log"; }

# ---- restore: delete-after-restore ----
new_stub del-files
restore x "$work/del-files-dest"
want "delete: hit" hit true
want_deleted "delete: used marker and output only" "10 20"
new_stub del-verdict
restore x
want_deleted "delete: verdict-only restore deletes the output too" "10 20"
new_stub del-nofiles; echo '{"artifacts":[]}' > "$STUB/list-$key-files.json"
restore x
want_deleted "delete: verdict-only save, marker only" "10"
lacks "delete: no warning" "::warning"
new_stub keep
DELETE_AFTER=false restore x "$work/keep-dest"
want "delete-after-restore false: hit" hit true
want_deleted "delete-after-restore false: nothing deleted" ""
new_stub del-miss
marker_zip "$STUB/zip-10.zip" "{\"tree\":\"$tree\",\"version\":\"1.2.0\"}"
restore x
want_deleted "delete: nothing on a miss" ""
new_stub del-dlfail; rm "$STUB/zip-20.zip"
restore x "$work/del-dlfail-dest"
want_deleted "delete: nothing when the output download fails" ""

new_stub del-403; touch "$STUB/delete.403"
restore x "$work/del-403-dest"
want "403 on delete: still a hit" hit true
want "403 on delete: tests passed" tests-passed true
has "403 on delete: warns, names the permission" "::warning title=build-reuse::Deleting artifact 20 was refused (HTTP 403). Add 'actions: write'"
[ "$(grep -c '^::warning' <<< "$log")" = 1 ] && ok "403 on delete: one warning" || bad "one warning" "$log"
for code in 404 net; do
  new_stub "del-$code"; touch "$STUB/delete.$code"
  restore x
  want "$code on delete: still a hit" hit true
  has "$code on delete: notice" "::notice title=build-reuse::Deleting artifact 10 failed"
  lacks "$code on delete: no warning" "::warning"
done

# ---- save: superseded artifacts of the same pull request ----
wf_run() { # id number [branch] [head-repo-id] [created]
  printf '{"id":%s,"run_number":%s,"head_branch":"%s","head_repository":{"id":%s},"created_at":"%s"}' \
    "$1" "$2" "${3:-feat/x}" "${4:-42}" "${5:-2026-12-02T00:00:00Z}"
}
art() { # id name [expired]
  printf '{"id":%s,"name":"%s","expired":%s}' "$1" "$2" "${3:-false}"
}
old="$(printf '%040d' 1)"; older="$(printf '%040d' 2)"
save_stub() { # NAME: this run is 300 (#5) of workflow 77
  STUB="$work/$1"; mkdir -p "$STUB"; export STUB
  echo '{"id":300,"workflow_id":77,"run_number":5}' > "$STUB/run-300.json"
  printf '{"workflow_runs":[%s,%s,%s,%s,%s,%s,%s]}' \
    "$(wf_run 301 6)" "$(wf_run 300 5)" "$(wf_run 299 4)" "$(wf_run 298 3)" \
    "$(wf_run 297 2 feat/other)" "$(wf_run 296 2 feat/x 99)" \
    "$(wf_run 295 1 feat/x 42 2026-11-01T00:00:00Z)" > "$STUB/workflow-runs.json"
  printf '{"artifacts":[%s,%s,%s,%s,%s,%s]}' "$(art 1 "build-$old")" "$(art 2 "build-$old-files")" \
    "$(art 3 "build-linux-$old")" "$(art 4 dist)" "$(art 5 "other-$old")" "$(art 6 "build-$older" true)" \
    > "$STUB/artifacts-of-299.json"
  printf '{"artifacts":[%s]}' "$(art 7 "build-$older")" > "$STUB/artifacts-of-298.json"
  local run
  for run in 301 300 297 296 295; do
    printf '{"artifacts":[%s]}' "$(art "$run" "build-$old")" > "$STUB/artifacts-of-$run.json"
  done
}
cleanup() { # env HEAD_REPO_ID: sets $log and $rc
  log="$(PATH="$work/bin:$PATH" API=https://api.test REPO=zannagh/demo GH_TOKEN=dummy NAME=build \
    HEAD_BRANCH=feat/x HEAD_REPO_ID="${HEAD_REPO_ID-42}" PR_CREATED=2026-12-01T00:00:00Z RUN_ID=300 \
    "$root/build-reuse/cleanup-superseded.sh" 2>&1)"
  rc=$?
}
exit_ok() { [ "$rc" = 0 ] && ok "$1: exit 0" || bad "$1" "exit $rc: $log"; }

save_stub sup
cleanup
exit_ok "cleanup"
want_deleted "cleanup: only earlier runs of this PR, only this name" "1 2 7"
grep -q '/actions/workflows/77/runs' "$STUB/requests" && ok "cleanup: asks for this workflow only" || bad "workflow query" "$(cat "$STUB/requests")"
grep -q 'branch=feat/x .*event=pull_request' "$STUB/requests" && ok "cleanup: branch and event filter" || bad "branch query" "$(cat "$STUB/requests")"
save_stub sup-403; touch "$STUB/delete.403"
cleanup
exit_ok "cleanup 403 on delete"
has "cleanup 403 on delete: warning" "Add 'actions: write'"
want_deleted "cleanup 403 on delete: tries the rest" "1 2 7"
save_stub sup-list403; touch "$STUB/workflow-runs.json.403"
cleanup
exit_ok "cleanup 403 on lookup"
has "cleanup 403 on lookup: warning" "::warning title=build-reuse::"
want_deleted "cleanup 403 on lookup: nothing deleted" ""
save_stub sup-net; rm "$STUB/run-300.json"
cleanup
exit_ok "cleanup lookup error"
has "cleanup lookup error: notice" "::notice"
save_stub sup-garbage; echo '{"message":"Not Found"}' > "$STUB/workflow-runs.json"
cleanup
exit_ok "cleanup unexpected response"
want_deleted "cleanup unexpected response: nothing deleted" ""
save_stub sup-norepo
HEAD_REPO_ID="" cleanup
exit_ok "cleanup without head repository"
want_deleted "cleanup without head repository: nothing deleted" ""

echo "passed=$pass failed=$fail"
[ "$fail" = 0 ]
