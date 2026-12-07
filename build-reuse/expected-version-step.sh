#!/usr/bin/env bash
# Implements build-reuse/expected-version. Never fails the pull request: if no
# version can be computed it warns and outputs an empty version, so that
# build-reuse/save records only the test verdict.
# Env: BASE TITLE PREFIX GITHUB_OUTPUT
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

git fetch --no-tags -q origin "+refs/heads/$BASE:refs/remotes/origin/$BASE" || true
if out="$("$here/expected-version.sh" --base "origin/$BASE" --title "$TITLE" --prefix "$PREFIX")"; then
  version="$(printf '%s\n' "$out" | sed -n 's/^version=//p')"
  echo "Expected version after merge: ${version:-none}"
else
  version=""
  echo "::warning title=build-reuse::No version could be computed (reason in the log above). Only the test verdict can be saved; main will build again."
fi
echo "version=$version" >> "$GITHUB_OUTPUT"
