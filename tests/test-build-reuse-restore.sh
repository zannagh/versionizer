#!/usr/bin/env bash
# End-to-end test of build-reuse/restore.sh against a stubbed GitHub API: a fake
# `curl` on PATH serves recorded JSON and zip files. Needs zip, unzip and jq.
# Usage: tests/test-build-reuse-restore.sh [WORKDIR]
set -uo pipefail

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
out=""; name=""; url=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    --data-urlencode) case "$2" in name=*) name="${2#name=}" ;; esac; shift 2 ;;
    http*) url="$1"; shift ;;
    *) shift ;;
  esac
done
case "$url" in
  */actions/artifacts) src="$STUB/list-$name.json" ;;
  */actions/artifacts/*/zip) id="${url%/zip}"; src="$STUB/zip-${id##*/}.zip" ;;
  */actions/runs/*) src="$STUB/run-${url##*/}.json" ;;
  */repos/*/*) src="$STUB/repo.json" ;;
  *) exit 22 ;;
esac
[ -f "$src" ] || exit 22
if [ -n "$out" ]; then cp "$src" "$out"; else cat "$src"; fi
STUB
chmod +x "$work/bin/curl"

# Repo: v1.0.0 plus a squash-merged feature on main => version 1.1.0.
repo="$work/repo"; mkdir -p "$repo"; git -C "$repo" init -q -b main; cd "$repo" || exit 1
echo a > f; git add f; git commit -q -m "chore: init"; git tag v1.0.0
echo b > g; git add g; git commit -q -m "feat: add x" -m "* feat: add x"
git update-ref refs/remotes/origin/main main
tree="$(git rev-parse 'HEAD^{tree}')"; key="build-$tree"

artifact() { # id run-id created
  printf '{"id":%s,"name":"x","expired":false,"created_at":"%s","workflow_run":{"id":%s,"head_repository_id":42,"repository_id":42}}' "$1" "$3" "$2"
}
run_json() { # path
  printf '{"conclusion":"success","event":"pull_request","head_branch":"feat/x","path":"%s","head_repository":{"full_name":"zannagh/demo"}}' "$1"
}
marker_zip() { # dest marker-json
  local d; d="$(mktemp -d)"; printf '%s' "$2" > "$d/build-reuse.json"; (cd "$d" && zip -q m.zip build-reuse.json); cp "$d/m.zip" "$1"
}
files_zip() { # dest
  local d; d="$(mktemp -d)"; mkdir "$d/dist"; echo built > "$d/dist/app.txt"; (cd "$d" && zip -q -r f.zip dist); cp "$d/f.zip" "$1"
}

# new_stub NAME: API with run 200 (pr.yml, older) and run 201 (lint.yml, newer).
new_stub() {
  STUB="$work/$1"; mkdir -p "$STUB"; export STUB
  echo '{"id":42}' > "$STUB/repo.json"
  run_json .github/workflows/pr.yml > "$STUB/run-200.json"
  run_json .github/workflows/lint.yml > "$STUB/run-201.json"
  printf '{"artifacts":[%s,%s]}' "$(artifact 11 201 2026-12-02T00:00:00Z)" "$(artifact 10 200 2026-12-01T00:00:00Z)" > "$STUB/list-$key.json"
  marker_zip "$STUB/zip-11.zip" "{\"tree\":\"$tree\",\"version\":\"1.1.0\"}"
  marker_zip "$STUB/zip-10.zip" "{\"tree\":\"$tree\",\"version\":\"1.1.0\"}"
  printf '{"artifacts":[%s]}' "$(artifact 20 200 2026-12-01T00:00:00Z)" > "$STUB/list-$key-files.json"
  files_zip "$STUB/zip-20.zip"
}

restore() { # _ [want_path] [workflow]: runs restore.sh, sets $log and $outputs
  local o="$work/out-$RANDOM"; : > "$o"
  log="$(cd "$repo" && PATH="$work/bin:$PATH" API=https://api.test REPO=zannagh/demo GH_TOKEN=dummy GITHUB_OUTPUT="$o" \
    RUNNER_TEMP="$work" NAME=build EVENTS=pull_request WORKFLOW="${3-.github/workflows/pr.yml}" WANT_PATH="${2:-}" \
    PREFIX=v DEFAULT_BRANCH=main "$root/build-reuse/restore.sh" 2>&1)"
  outputs="$(cat "$o")"
}
out() { printf '%s\n' "$outputs" | sed -n "s/^$1=//p" | tail -1; }
want() { # name key value
  [ "$(out "$2")" = "$3" ] && ok "$1" || bad "$1" "want $2=$3, got '$(out "$2")' ($log)"
}

new_stub verdict
restore x
want "S3: lint run skipped, older pr run wins (verdict only)" hit true
want "S3: run id of the pr run" run-id 200
want "version output" version 1.1.0

new_stub files; dest="$work/files-dest"
restore x "$dest"
want "files: hit" hit true
[ "$(cat "$dest/dist/app.txt" 2>/dev/null)" = built ] && ok "files: output restored" || bad "files" "missing"

new_stub fallback; dest="$work/fallback-dest"
printf '{"artifacts":[%s,%s]}' "$(artifact 12 202 2026-12-03T00:00:00Z)" "$(artifact 10 200 2026-12-01T00:00:00Z)" > "$STUB/list-$key.json"
run_json .github/workflows/pr.yml > "$STUB/run-202.json"
marker_zip "$STUB/zip-12.zip" "{\"tree\":\"$tree\",\"version\":\"1.1.0\"}"
restore x "$dest"
want "S3: newest has no files, next candidate is tried" run-id 200
want "S3: fallback hit" hit true

new_stub nofiles; dest="$work/nofiles-dest"
printf '{"artifacts":[]}' > "$STUB/list-$key-files.json"
restore x "$dest"
want "no files anywhere: miss" hit false
[ ! -e "$dest" ] && ok "no partial output on a miss" || bad "partial output" "$dest exists"

new_stub mismatch
marker_zip "$STUB/zip-10.zip" "{\"tree\":\"$tree\",\"version\":\"1.2.0\"}"
restore x
want "version mismatch: miss" hit false

new_stub noversion
marker_zip "$STUB/zip-10.zip" "{\"tree\":\"$tree\"}"
restore x "$work/noversion-dest"
want "B1: marker without version and path set: miss" hit false
restore x
want "B1: marker without version, verdict only: hit" hit true

new_stub emptyver
marker_zip "$STUB/zip-10.zip" "{\"tree\":\"$tree\",\"version\":\"\"}"
restore x
want "B1: marker with empty version vs 1.1.0: miss" hit false

new_stub noid
echo '{}' > "$STUB/repo.json"
restore x
want "nit: missing repo id is a miss" hit false
[[ "$log" == *"repository lookup failed"* ]] && ok "nit: reported as lookup failure, not fork" || bad "repo id notice" "$log"

new_stub noworkflow
restore x "" ""
want "S3: workflow input required" hit false

new_stub injection
printf '{"message":"bad\\n::set-output name=hit::true"}' > "$STUB/list-$key.json"
restore x
[ "$(printf '%s\n' "$log" | grep -c '^::')" = 1 ] && ok "nit: notice text has no injected command" || bad "notice injection" "$log"
want "API error: miss" hit false

echo "passed=$pass failed=$fail"
[ "$fail" = 0 ]
