# Sourced by the stubbed-API tests of build-reuse: a fake `curl` on PATH serves
# recorded JSON and zip files, plus a repository with a squash-merged PR.
# Takes the work directory as $1 of the sourcing script. Needs zip, unzip, jq.
# shellcheck shell=bash disable=SC2034
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="${1:-$(mktemp -d)}"
mkdir -p "$work/bin"
pass=0; fail=0

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1: $2"; }

cat > "$work/bin/curl" <<'STUB'
#!/usr/bin/env bash
# Fake curl: serves files from $STUB by URL shape; unknown -> exit 22 like curl -f.
out=""; name=""; url=""; method=GET; page=1
echo "$*" >> "$STUB/requests"
while [ $# -gt 0 ]; do
  case "$1" in
    -X) method="$2"; shift 2 ;;
    -o) out="$2"; shift 2 ;;
    --data-urlencode) case "$2" in name=*) name="${2#name=}" ;; page=*) page="${2#page=}" ;; esac; shift 2 ;;
    http*) url="$1"; shift ;;
    *) shift ;;
  esac
done
if [ "$method" = DELETE ]; then # $STUB/delete.<code> makes every delete fail
  echo "${url##*/}" >> "$STUB/deleted"
  for code in 403 404; do
    [ ! -f "$STUB/delete.$code" ] || { echo "curl: (22) The requested URL returned error: $code" >&2; exit 22; }
  done
  [ ! -f "$STUB/delete.net" ] || { echo "curl: (7) Failed to connect" >&2; exit 7; }
  exit 0
fi
case "$url" in
  */actions/runs/*/jobs) # jobs-<run>.json, further pages jobs-<run>.json.p<N>
    id="${url%/jobs}"; id="${id%/attempts/*}"; src="$STUB/jobs-${id##*/}.json"
    [ "$page" = 1 ] || src="$src.p$page" ;;
  */actions/runs/*/artifacts) id="${url%/artifacts}"; src="$STUB/artifacts-of-${id##*/}.json" ;;
  */actions/workflows/*/runs) src="$STUB/workflow-runs.json" ;;
  */actions/artifacts) src="$STUB/list-$name.json" ;;
  */actions/artifacts/*/zip) id="${url%/zip}"; src="$STUB/zip-${id##*/}.zip" ;;
  */actions/runs/*) src="$STUB/run-${url##*/}.json" ;;
  */commits/*/pulls) src="$STUB/pulls.json" ;;
  */pulls) src="$STUB/branch-pulls.json" ;;
  */issues/*/events) id="${url%/events}"; src="$STUB/events-${id##*/}.json" ;;
  */repos/*/*) src="$STUB/repo.json" ;;
  *) exit 22 ;;
esac
if [ -f "$src.403" ]; then echo "curl: (22) The requested URL returned error: 403" >&2; exit 22; fi
[ -f "$src" ] || exit 22
if [ -n "$out" ]; then cp "$src" "$out"; else cat "$src"; fi
STUB
chmod +x "$work/bin/curl"

# Origin: v1.0.0 plus a squash-merged feature on main => version 1.1.0. main
# also moved while the PR was open. The checkout under test only has main, so
# the PR heads have to be fetched.
origin="$work/origin"; mkdir -p "$origin"; git -C "$origin" init -q -b main; cd "$origin" || exit 1
echo a > f; git add f; git commit -q -m "chore: init"; git tag v1.0.0
branch() { # name file content: one commit on top of main; prints its sha
  git checkout -q -b "$1" main; echo "$3" > "$2"; git add "$2"; git commit -q -m "feat: $1"
  git rev-parse HEAD; git checkout -q main
}
pr_head="$(branch pr g b)"
other_head="$(branch other h evil)"
conflict_head="$(branch conflict f theirs)"
echo moved > f; git commit -q -am "chore: move"
git merge -q --squash pr >/dev/null 2>&1; git commit -q -m "feat: add x" -m "* feat: add x"
squash="$(git rev-parse HEAD)"
tree="$(git rev-parse 'HEAD^{tree}')"; key="build-$tree"
repo="$work/repo"
git clone -q --no-local --single-branch --branch main "file://$origin" "$repo"
cd "$repo" || exit 1
git cat-file -e "$pr_head^{commit}" 2>/dev/null && bad "setup" "PR head already in the checkout"

artifact() { # id run-id created
  printf '{"id":%s,"name":"x","expired":false,"created_at":"%s","workflow_run":{"id":%s,"head_repository_id":42,"repository_id":42}}' "$1" "$3" "$2"
}
run_json() { # path [head-sha] [event] [branch]
  printf '{"conclusion":"success","event":"%s","head_branch":"%s","head_sha":"%s","path":"%s","head_repository":{"full_name":"zannagh/demo"}}' \
    "${3:-pull_request}" "${4:-feat/x}" "${2-$pr_head}" "$1"
}
marker_zip() { # dest marker-json
  local d; d="$(mktemp -d)"; printf '%s' "$2" > "$d/build-reuse.json"; (cd "$d" && zip -q m.zip build-reuse.json); cp "$d/m.zip" "$1"
}
files_zip() { # dest
  local d; d="$(mktemp -d)"; mkdir "$d/dist"; echo built > "$d/dist/app.txt"; (cd "$d" && zip -q -r f.zip dist); cp "$d/f.zip" "$1"
}

fx="$root/tests/fixtures/build-reuse"
stub_pulls() { # fixture [file] [head-sha]: as an API response, @HEAD@ filled in
  sed "s/@HEAD@/${3-$pr_head}/g" "$fx/$1" > "$STUB/${2:-pulls.json}"
}

# new_stub NAME: API with run 200 (pr.yml, older) and run 201 (lint.yml, newer).
new_stub() {
  STUB="$work/$1"; mkdir -p "$STUB"; export STUB
  echo '{"id":42}' > "$STUB/repo.json"
  stub_pulls pulls-default.json
  stub_pulls pulls-default.json branch-pulls.json
  echo '[{"event":"merged"}]' > "$STUB/events-7.json"
  run_json .github/workflows/pr.yml > "$STUB/run-200.json"
  run_json .github/workflows/lint.yml > "$STUB/run-201.json"
  printf '{"artifacts":[%s,%s]}' "$(artifact 11 201 2026-12-02T00:00:00Z)" "$(artifact 10 200 2026-12-01T00:00:00Z)" > "$STUB/list-$key.json"
  marker_zip "$STUB/zip-11.zip" "{\"tree\":\"$tree\",\"version\":\"1.1.0\"}"
  marker_zip "$STUB/zip-10.zip" "{\"tree\":\"$tree\",\"version\":\"1.1.0\"}"
  printf '{"artifacts":[%s]}' "$(artifact 20 200 2026-12-01T00:00:00Z)" > "$STUB/list-$key-files.json"
  files_zip "$STUB/zip-20.zip"
}

restore() { # _ [want_path] [workflow]; env CALLER_VERSION, EVENTS, DELETE_AFTER: runs restore.sh, sets $log and $outputs
  local o="$work/out-$RANDOM"; : > "$o"
  log="$(cd "$repo" && PATH="$work/bin:$PATH" API=https://api.test REPO=zannagh/demo GH_TOKEN=dummy GITHUB_OUTPUT="$o" \
    RUNNER_TEMP="$work" NAME=build EVENTS="${EVENTS:-pull_request}" CALLER_VERSION="${CALLER_VERSION:-}" WORKFLOW="${3-.github/workflows/pr.yml}" WANT_PATH="${2:-}" \
    PREFIX=v DEFAULT_BRANCH=main DELETE_AFTER="${DELETE_AFTER-true}" "$root/build-reuse/restore.sh" 2>&1)"
  outputs="$(cat "$o")"
}
out() { printf '%s\n' "$outputs" | sed -n "s/^$1=//p" | tail -1; }
want() { # name key value
  [ "$(out "$2")" = "$3" ] && ok "$1" || bad "$1" "want $2=$3, got '$(out "$2")' ($log)"
}
