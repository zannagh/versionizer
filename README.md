# versionizer

Reusable GitHub Actions and build tooling for consistent semantic versioning across Java/Kotlin and .NET projects. Built on [GitVersion](https://gitversion.net/).

## Actions

All actions are composite and can be referenced as:

```yaml
uses: zannagh/versionizer/<action>@v2
```

### `calculate-version`

Sets up GitVersion and calculates semantic version properties from git history. Ships with built-in default configs so you don't need a `GitVersion.yml` in your repo.

**Config resolution priority:**
1. `config-file` input (explicit override)
2. Repo-level `GitVersion.yml` / `GitVersion.yaml` (auto-discovered)
3. Bundled default for the chosen `strategy`

**Inputs:**

| Input | Default | Description |
|-------|---------|-------------|
| `gitversion-version` | `6.x` | GitVersion version spec to install |
| `strategy` | `continuous-deployment` | Default strategy when no `GitVersion.yml` exists in the repo. Options: `continuous-deployment` (every commit to main gets a prerelease, tags produce stable versions) or `continuous-delivery` (.NET-friendly, manual release gating, assembly versioning formats) |
| `config-file` | `''` | Path to a custom GitVersion config file. Overrides both repo config and strategy default |

**Outputs:**

| Output | Description |
|--------|-------------|
| `majorMinorPatch` | `Major.Minor.Patch` string (e.g. `1.2.3`) |
| `fullSemVer` | Full semantic version with prerelease info |
| `semVer` | Semantic version |
| `major` / `minor` / `patch` | Individual version components |
| `preReleaseLabel` | Prerelease label (e.g. `pre`, `beta`) |
| `preReleaseNumber` | Prerelease number |
| `commitsSinceVersionSource` | Commits since the last version tag |
| `assemblySemVer` | Assembly version (for .NET) |
| `assemblySemFileVer` | Assembly file version (for .NET) |
| `informationalVersion` | Informational version (for .NET) |
| `branchName` / `sha` / `shortSha` | Git context |
| `configSource` | Where the config came from: `repo`, `default`, or `custom` |

**Usage:**

```yaml
# Minimal — uses bundled continuous-deployment config if no GitVersion.yml in repo
- uses: actions/checkout@v7
  with:
    fetch-depth: 0  # Required for GitVersion

- uses: zannagh/versionizer/calculate-version@v2
  id: version

- run: echo "Version is ${{ steps.version.outputs.fullSemVer }}"
```

```yaml
# .NET project — use the continuous-delivery strategy
- uses: zannagh/versionizer/calculate-version@v2
  id: version
  with:
    strategy: continuous-delivery
```

```yaml
# Inject a custom config file
- uses: zannagh/versionizer/calculate-version@v2
  id: version
  with:
    config-file: ./my-custom-gitversion.yml
```

---

### `check-release`

Determines whether a release should be created. Checks the GitHub event type, commit message conventions, and changed files.

Commits prefixed with `ci:`, `docs:`, `build:`, or `chore:` are considered non-code and skip releases. Only files that look like actual source code trigger a release (documentation, config, and CI files are excluded).

**Inputs:**

| Input | Default | Description |
|-------|---------|-------------|
| `event-name` | *required* | `github.event_name` |
| `is-dry-run` | `false` | Dry-run mode (still proceeds with release) |
| `force-release` | `false` | Force release regardless of changes |

**Outputs:**

| Output | Description |
|--------|-------------|
| `should_release` | `true` if a release should be created |
| `is_manual_release` | `true` if triggered from a GitHub Release event |
| `skip_reason` | Why the release was skipped (empty if not) |

**Usage:**

```yaml
- uses: zannagh/versionizer/check-release@v2
  id: release-check
  with:
    event-name: ${{ github.event_name }}
    is-dry-run: ${{ inputs.dry_run }}

- name: Build
  if: steps.release-check.outputs.should_release == 'true'
  run: ./build.sh
```

---

### `determine-version`

Computes a final version string from GitVersion outputs and release context. For manual releases (GitHub Release events), extracts the version from the tag. For automatic releases, formats as `{semver}-{prefix}.{number}`.

**Inputs:**

| Input | Default | Description |
|-------|---------|-------------|
| `is-manual-release` | *required* | From `check-release` output |
| `release-tag-name` | `''` | GitHub release tag (e.g. `v1.2.3`) |
| `release-prerelease` | `false` | Whether the GitHub release is a prerelease |
| `semver` | `''` | `majorMinorPatch` from `calculate-version` |
| `prerelease-number` | `''` | `preReleaseNumber` from `calculate-version` |
| `commits-since` | `''` | `commitsSinceVersionSource` from `calculate-version` |
| `prerelease-prefix` | `pre` | Prerelease label (`pre`, `beta`, `rc`, etc.) |

**Outputs:**

| Output | Description |
|--------|-------------|
| `version` | The computed version string (e.g. `1.2.3` or `1.2.3-pre.5`) |
| `is_prerelease` | `true` if this is a prerelease build |

**Usage:**

```yaml
- uses: zannagh/versionizer/determine-version@v2
  id: mod-ver
  with:
    is-manual-release: ${{ steps.release-check.outputs.is_manual_release }}
    release-tag-name: ${{ github.event.release.tag_name }}
    semver: ${{ steps.version.outputs.majorMinorPatch }}
    prerelease-number: ${{ steps.version.outputs.preReleaseNumber }}
    commits-since: ${{ steps.version.outputs.commitsSinceVersionSource }}
    prerelease-prefix: beta  # optional, defaults to "pre"
```

---

### `generate-changelog`

Generates changelog content from git history (automatic releases) or the GitHub release body (manual releases).

**Inputs:**

| Input | Default | Description |
|-------|---------|-------------|
| `is-manual-release` | *required* | From `check-release` output |
| `release-body` | `''` | Body of the GitHub release (manual releases) |
| `mod-version` | *required* | Version string (fallback text if no content) |
| `repository` | *required* | `github.repository` for changelog links |

**Outputs:**

| Output | Description |
|--------|-------------|
| `content` | The generated changelog markdown |

**Usage:**

```yaml
- uses: zannagh/versionizer/generate-changelog@v2
  id: changelog
  with:
    is-manual-release: ${{ steps.release-check.outputs.is_manual_release }}
    release-body: ${{ github.event.release.body }}
    mod-version: ${{ steps.mod-ver.outputs.version }}
    repository: ${{ github.repository }}
```

---

### `create-prerelease`

Creates a GitHub prerelease from build artifacts. Downloads the specified artifact, logs a preview of the release, and creates it via `softprops/action-gh-release`. The calling workflow must have `contents: write` permission.

**Inputs:**

| Input | Default | Description |
|-------|---------|-------------|
| `version` | *required* | The version string (used for tag and release name) |
| `changelog` | `''` | Changelog/body content for the release |
| `artifact-name` | *required* | Name of the uploaded artifact to attach |
| `artifact-pattern` | `artifacts/**/*` | Glob pattern for files to attach |
| `tag-prefix` | `v` | Prefix for the git tag |
| `dry-run` | `false` | If true, preview only without creating the release |

**Outputs:**

| Output | Description |
|--------|-------------|
| `release-url` | URL of the created release (empty on dry run) |

**Usage:**

```yaml
- uses: zannagh/versionizer/create-prerelease@v2
  with:
    version: ${{ steps.mod-ver.outputs.version }}
    changelog: ${{ steps.changelog.outputs.content }}
    artifact-name: my-package-${{ steps.mod-ver.outputs.version }}
    artifact-pattern: artifacts/**/*.nupkg
    dry-run: ${{ inputs.dry_run }}
```

---

### `workflow-summary`

Generates a comprehensive GitHub Actions step summary with job results, version info, release decision details, and changelog. Writes to `GITHUB_STEP_SUMMARY`. Add project-specific sections via the `additional-sections` input.

**Inputs:**

| Input | Default | Description |
|-------|---------|-------------|
| `version` | `''` | The package/release version |
| `is-prerelease` | `''` | Whether this is a prerelease |
| `semver` | `''` | The `majorMinorPatch` from GitVersion |
| `full-semver` | `''` | The `fullSemVer` from GitVersion |
| `prerelease-number` | `''` | The `preReleaseNumber` from GitVersion |
| `commits-since` | `''` | The `commitsSinceVersionSource` from GitVersion |
| `should-release` | `''` | Whether a release should be created |
| `is-manual-release` | `''` | Whether this is a manual release |
| `skip-reason` | `''` | Why the release was skipped |
| `changelog` | `''` | The generated changelog content |
| `job-results` | `''` | Multiline list of job results in `Job Name=status` format |
| `additional-sections` | `''` | Additional markdown to append (for project-specific sections) |

**Usage:**

```yaml
- uses: zannagh/versionizer/workflow-summary@v2
  with:
    version: ${{ needs.analyze.outputs.version }}
    is-prerelease: ${{ needs.analyze.outputs.is_prerelease }}
    semver: ${{ needs.analyze.outputs.semver }}
    full-semver: ${{ needs.analyze.outputs.full_semver }}
    prerelease-number: ${{ needs.analyze.outputs.prerelease_number }}
    commits-since: ${{ needs.analyze.outputs.commits_since }}
    should-release: ${{ needs.analyze.outputs.should_release }}
    is-manual-release: ${{ needs.analyze.outputs.is_manual_release }}
    skip-reason: ${{ needs.analyze.outputs.skip_reason }}
    changelog: ${{ needs.changelog.outputs.content }}
    job-results: |
      Build=${{ needs.build.result }}
      Test=${{ needs.test.result }}
      Publish=${{ needs.publish.result }}
    additional-sections: |
      ### My Custom Section

      - **Package**: my-package
      - **Feed**: `https://nuget.pkg.github.com/my-org/index.json`
```

---

### `setup-gradle-env`

Sets up a Java/Kotlin Gradle build environment: validates the Gradle wrapper, installs JDK, configures Gradle, and makes `gradlew` executable.

**Inputs:**

| Input | Default | Description |
|-------|---------|-------------|
| `java-version` | `25` | JDK version |
| `java-distribution` | `temurin` | JDK distribution (`temurin`, `microsoft`, `corretto`, etc.) |
| `gradlew-path` | `./gradlew` | Path to the Gradle wrapper script |
| `cache-provider` | `basic` | Gradle caching implementation. `basic` is MIT-licensed. `enhanced` uses Gradle's proprietary `gradle-actions-caching` component and implies acceptance of the [Gradle Terms of Use](https://gradle.com/legal/terms-of-use/). |

**Usage:**

```yaml
- uses: actions/checkout@v7

- uses: zannagh/versionizer/setup-gradle-env@v2
  with:
    java-version: '21'

- run: ./gradlew build
```

---

### `setup-dotnet-env`

Sets up the .NET SDK with optional NuGet private feed authentication and GitVersion CLI tooling.

**Inputs:**

| Input | Default | Description |
|-------|---------|-------------|
| `dotnet-version` | `9.0.x` | .NET SDK version |
| `nuget-source-url` | `''` | Private NuGet feed URL (e.g. GitHub Packages) |
| `nuget-auth-token` | `''` | Auth token for the private feed |
| `install-gitversion-tool` | `true` | Install `gitversion.tool` globally |

**Usage:**

```yaml
- uses: actions/checkout@v7
  with:
    fetch-depth: 0

- uses: zannagh/versionizer/setup-dotnet-env@v2
  with:
    dotnet-version: '9.0.x'
    nuget-source-url: https://nuget.pkg.github.com/my-org/index.json
    nuget-auth-token: ${{ secrets.PACKAGES_READ_PAT }}
```

---

## Release bot (v3)

A reusable workflow that turns conventional commits on `main` into stable releases. It looks at **all** commits since the last stable tag (`<prefix>X.Y.Z`, prereleases are ignored):

| Commit | Bump |
|---|---|
| `feat:` | minor |
| `fix:`, `perf:` | patch |
| `type!:`, `type(scope)!:` or a `BREAKING CHANGE:` footer | major (minor while the version is `0.x`) |
| `chore`, `ci`, `docs`, `build`, `test`, `refactor`, `style`, `revert` | no release |

Call it from a workflow that runs on push to `main`:

```yaml
jobs:
  release:
    permissions:
      contents: write
    uses: zannagh/versionizer/.github/workflows/release.yml@v3

  publish:
    needs: release
    if: needs.release.outputs.released == 'true'
    runs-on: ubuntu-latest
    steps:
      - run: echo "Publishing ${{ needs.release.outputs.version }}"
```

See `examples/release-bot-caller.yml` for a full caller.

| Input | Default | Meaning |
|---|---|---|
| `mode` | `mode` from `.github/versionizer.yml`, else `dry-run` | `dry-run`, `release` or `off` |
| `tag-prefix` | `v` | Prefix of release tags |
| `runs-on` | `ubuntu-latest` | Runner label |
| `versionizer-ref` | `v3` | Ref of this repo that provides the scripts |

| Output | Meaning |
|---|---|
| `version`, `tag` | The next version, or the one already on `HEAD`; empty if nothing is releasable |
| `released` | `true` only if this run created the tag and release |
| `changelog` | Changelog grouped into Breaking changes, Features, Fixes and Other |

Modes:

- `dry-run`: computes the version and changelog, writes them to the job summary, changes nothing.
- `release`: creates the tag and a stable GitHub release with the changelog. Nothing happens if `HEAD` is already tagged or there is nothing to release.
- `off`: does nothing and succeeds.

Per-repo configuration lives in `.github/versionizer.yml`:

```yaml
mode: dry-run   # dry-run | release | off
```

The release is created with `GITHUB_TOKEN`, so it does not start `release: published` workflows. Publish in a later job that reads the outputs, as shown above. The calculator is plain bash (`release/`) and is tested by `tests/test-next-version.sh`.

## Pull request title check (v3)

With squash merges the pull request title becomes the commit on `main`, and that commit is what the release bot reads. This check fails a pull request whose title is not a conventional commit:

```
type(optional-scope)!: subject
```

It parses the title with the same expression and the same list of types as the release bot (`release/commits.sh`), so a title that passes is a commit the release bot understands:

| Title | Release after the merge |
|---|---|
| `feat: …` | minor |
| `fix: …`, `perf: …` | patch |
| any type with `!`, as in `feat!: …` or `fix(api)!: …` | major (minor while the version is `0.x`) |
| `refactor`, `chore`, `ci`, `docs`, `build`, `test`, `style`, `revert` | none from the title alone |

Call the reusable workflow from a workflow of its own (`examples/pr-title-caller.yml`):

```yaml
name: PR title

on:
  pull_request:
    types: [opened, edited, synchronize, reopened]

permissions:
  contents: read

jobs:
  pr-title:
    uses: zannagh/versionizer/.github/workflows/pr-title.yml@v3
```

`edited` runs the check again when the title changes. The workflow reads only the title from the event, checks out none of the pull request's code and uses no secrets, so it is safe on `pull_request` for pull requests from forks; do not move it to `pull_request_target`.

| Input | Default | Meaning |
|---|---|---|
| `types` | the types above | Allowed types, separated by spaces or commas. Replaces the default list |
| `require-scope` | `false` | `true` requires a scope, as in `fix(parser): …` |
| `max-length` | `72` | Longest allowed title in characters; `0` turns the limit off |
| `title` | title of the pull request | Title to check |
| `runs-on` | `ubuntu-latest` | Runner label |
| `versionizer-ref` | `v3` | Ref of this repo that provides the scripts |
| `versionizer-repository` | `zannagh/versionizer` | Repository that provides the scripts; only a fork of this repo changes it |

**Pinning.** The scripts are checked out at `versionizer-ref`, whatever follows the `@` of `uses:`. If you pin the workflow to a commit SHA or a full version, set `versionizer-ref` to the same value, or the scripts still follow the moving `v3` tag:

```yaml
jobs:
  pr-title:
    uses: zannagh/versionizer/.github/workflows/pr-title.yml@<sha>
    with:
      versionizer-ref: <the same sha>
```

Rules: the type is one of the allowed types (upper case is accepted, the release bot lowers it), a scope may not be empty, a space follows the colon, the subject is not empty, and the title is one line. A failing run shows the reason, the expected form and the allowed types. A type of your own that the release bot does not know never causes a release, unless it carries a `!`. The length is counted in characters, not bytes.

**Reverts and Dependabot.** Two titles that GitHub writes for you are rejected: `Revert "feat: x"` from the revert button, and Dependabot's default `Bump x from 1 to 2`. Retitle them (`revert: feat: x`, `chore(deps): bump x from 1 to 2`), or give Dependabot a prefix in `.github/dependabot.yml`, under each entry of `updates`:

```yaml
    commit-message:
      prefix: "chore(deps)"
```

To use it as a step in a job you already have, call the composite action. It needs no checkout:

```yaml
- uses: zannagh/versionizer/check-pr-title@v3
  # with:
  #   types: feat, fix, chore
  #   require-scope: 'true'
  #   max-length: '100'
```

The action has the inputs `title`, `types`, `require-scope` and `max-length`, and the outputs `type`, `scope`, `breaking` (`1` or `0`) and `bump` (`major`, `minor`, `patch` or `none`: what the release bot does with a commit of this title alone, before the `0.x` rule).

**Make it a required check.** In the repository settings, add the check to the branch protection rule or ruleset of `main` under "Require status checks to pass". With the caller above the check is called `pr-title / Semantic title` (caller job, then the job in the reusable workflow); it can be picked once it has run on a pull request. Then make the squash commit take the title: under Settings → General → Pull Requests, allow squash merging only and set its default commit message to "Pull request title" (or "Pull request title and description"). With GitHub's own default, a pull request of a single commit is squashed with that commit's message and not with the checked title.

With "Pull request title and description" the description becomes the body of the commit, and the release bot reads that too: bullets in it that are conventional commits and a `BREAKING CHANGE:` footer count for the release, and this check does not look at them.

**Merge queue.** A required check must also report in the queue, or the queue waits for it forever. Add `merge_group:` to the `on:` of the caller. There is no title in that event, so the run passes without checking one; the title was checked on the pull request. If the caller has a `concurrency` group, let it fall back to the ref, as in `examples/pr-title-caller.yml`, so that queue runs do not cancel each other.

The check is plain bash (`check-pr-title/check-title.sh`) and is tested by `tests/test-check-title.sh`.

## Reuse PR builds

`build-reuse/*` lets push-to-main and release runs skip the build and the tests when the PR run already did both successfully for the very same code **and** the very same version.

**Merges need not wait for optional jobs, only for the `save` job.** `restore` requires the job that ran `build-reuse/save` to have succeeded; the rest of the run may still be running, or may have failed or been cancelled. So `save` must `needs:` every job whose result should gate reuse, and must not run when one of them failed (never a bare `if: always()` or `!cancelled()` on it).

If `save` needs a job that is skipped on pull requests, it inherits the skip and saves nothing. Give it a condition that checks every `needs.<job>.result` explicitly:

```yaml
save:
  needs: [build, e2e]     # e2e is skipped on pull requests
  if: ${{ !cancelled() && needs.build.result == 'success' && (needs.e2e.result == 'success' || needs.e2e.result == 'skipped') }}
```

Pick one of three modes, depending on where your version comes from:

| Mode | `save` | `restore` | When |
|---|---|---|---|
| Release-bot versions | `path`, `version` from `expected-version` | `path` | The release bot versions `main` |
| Caller versions | `path`, `version` you computed | `path`, `version` you computed | You version the code yourself and the PR run can know `main`'s version in advance |
| Verdict only | neither `path` nor `version` | neither `path` nor `version` | Everything else: skip only the tests, still build and pack on `main` |

`save` uploads build output only together with a `version`. When `restore` finds a trusted green save for the tree but its version differs or there is no output it can use, `hit` is `false` and `tests-passed` is `true`: build, but skip the tests.

**Caller versions** hit only when the version computed during the PR equals the one computed on `main`. Counter-based schemes, such as GitVersion prerelease counters, usually give a different version after the merge and will miss almost every time; use verdict only there.

How it works with release-bot versions:

1. The PR run builds a second time on the same runner with the version `main` will get after the merge (`build-reuse/expected-version`), and `build-reuse/save` uploads that output. The artifact is named `<name>-<tree sha>` and contains `build-reuse.json` with the tree SHA and that version. The tree is `git rev-parse HEAD^{tree}` of the tested commit; on `pull_request` that is the merge ref, i.e. the PR merged into the base at test time.
2. On `main` and on `release`, `build-reuse/restore` computes the version itself as usual and reports `hit=true` only if the tree **and** the version both match. Otherwise `hit=false` and the full build runs.
3. On a hit, the caller skips build and tests and publishes the restored output.

**Nothing is published with a wrong version only if you build with the version you hand to `save` and `restore`.** The actions compare those two strings; they never look inside your binaries. If the PR run builds with one version and records another, or `main` passes `restore` a version other than the one it would build with, a hit publishes the wrong one. An empty `version` on `restore` counts as not given and falls back to the release bot's calculation, so check that your own version step produced a value.

It hits when `main` did not change between the PR's last run and the merge (same tree, same version); otherwise the full run happens. The expected version assumes GitHub's squash message: subject = PR title, body = the PR's commit subjects as `* ` bullets. A repository that merges differently (merge commits, rebase) will see misses, never wrong versions. A breaking change that appears only in the PR body (a `BREAKING CHANGE:` footer) is not seen by the expected version; `main` then computes a different version and the run is a safe miss.

Without `path` and `version`, `save` and `restore` work as a plain test verdict: the marker alone is saved, and on a hit you skip only the tests and still build and pack with `main`'s own version.

With caller versions, replace `expected-version` by your own version step and give the same kind of value to both sides:

```yaml
# PR: save                                      # main: restore
- run: ./build.sh --version "$V" --out dist     - uses: zannagh/versionizer/build-reuse/restore@v3
- uses: zannagh/versionizer/build-reuse/save@v3   with:
  with:                                             workflow: .github/workflows/pr.yml
    path: dist                                      path: dist
    version: ${{ env.V }}                           version: ${{ steps.myversion.outputs.version }}
```

> **Warning:** only publish restored output when `hit` is `true`. Output restored for any other reason (or built without the expected version) carries the PR's version.

```yaml
# PR workflow
build:                       # normal PR build
  # ...
unit-tests:
  # ...
save:
  needs: [build, unit-tests]
  runs-on: ubuntu-latest
  permissions:
    actions: write        # delete what earlier runs of this PR saved
    contents: read
  steps:
    - uses: actions/checkout@v7
      with:
        fetch-depth: 0
    - id: expected
      uses: zannagh/versionizer/build-reuse/expected-version@v3
    - if: steps.expected.outputs.version != ''
      run: ./build.sh --version "${{ steps.expected.outputs.version }}" --out dist   # second build, same runner
    - uses: zannagh/versionizer/build-reuse/save@v3
      with:
        path: dist
        version: ${{ steps.expected.outputs.version }}
        needs: ${{ toJSON(needs) }}

# Main workflow (push to main, release)
restore:
  runs-on: ubuntu-latest
  permissions:
    actions: write        # read to look up the run, write to delete after a hit
    contents: read
    pull-requests: read
  outputs:
    hit: ${{ steps.restore.outputs.hit }}
    tests-passed: ${{ steps.restore.outputs.tests-passed }}
    version: ${{ steps.restore.outputs.version }}
  steps:
    - uses: actions/checkout@v7
      with:
        fetch-depth: 0
    - id: restore
      uses: zannagh/versionizer/build-reuse/restore@v3
      with:
        workflow: .github/workflows/pr.yml
        path: dist
        delete-after-restore: ${{ github.event_name == 'release' }}   # see Storage
    - uses: actions/upload-artifact@v7   # hand the restored output to later jobs
      if: steps.restore.outputs.hit == 'true'
      with:
        name: dist
        path: dist
        retention-days: 1
build:
  needs: restore
  if: needs.restore.outputs.hit != 'true'      # skip its test steps if tests-passed is 'true'
publish:
  needs: [restore, build]
  if: ${{ !cancelled() && !failure() }}
  # download `dist` (restored or freshly built) and publish
```

See `examples/build-reuse-caller.yml` for the full workflows.

### Storage

GitHub Actions bills artifact storage, so the actions keep as little as they can.

**What is stored.** `save` uploads the marker `<name>-<tree sha>` (a small JSON file) and, with `path` and `version`, the build output `<name>-<tree sha>-files`.

**When it is deleted.**

- By `restore`, after a hit (and after the download, if `path` is set): the used marker and its `-files` artifact. A miss deletes nothing, also when `tests-passed` is `true`.
- By `save` on `pull_request`, before uploading: what earlier runs of the same workflow saved under the same `name` for this pull request (same head repository and branch, since the pull request was opened), whatever the tree. Only the latest saved state of a pull request is kept.
- By GitHub, when `retention-days` is over (default 3). This covers everything else, for example pull requests that are closed unmerged. A merge or release later than that misses and builds as usual.

Set `delete-after-restore: false` when the same build is restored more than once: by several jobs (a matrix), or by `push` to `main` and later by `release`. For the latter, `${{ github.event_name == 'release' }}` keeps the artifacts on `main` and lets the release run delete them. After a deletion, re-running the restore job misses and runs the full build.

**Permissions.** `restore` needs `actions: read` and `pull-requests: read`. Deleting, in `restore` and in `save`, needs `actions: write` (which includes read). A failed deletion never fails the job: without `actions: write` a warning says so, other errors log a notice, and the artifacts stay until they expire. Pull requests from forks get a read-only token, so their older artifacts are only removed by retention.

Artifacts you upload yourself, such as the `dist` hand-over above, are not touched; give them a short `retention-days`.

### `build-reuse/expected-version`

For `pull_request` runs, with a checkout using `fetch-depth: 0`. Creates, in a throwaway worktree, the base branch plus one squash commit (subject = PR title, body = commit subjects as bullets) and runs the release bot's calculator on it.

| Input | Default | Meaning |
|---|---|---|
| `base-ref` | `github.base_ref` | Base branch |
| `title` | PR title | Subject of the squash commit |
| `tag-prefix` | `v` | Prefix of release tags |

Output `version`: empty if the merge would not release, or if no version can be computed: shallow checkout, not a PR run, or a PR title that is not a conventional commit while no commit makes the merge releasable. The latter cases log a warning; the step never turns the pull request red. Run your versioned build only when `version` is not empty. `save` then records just the test verdict, so `main` builds again and can skip the tests.

### `build-reuse/save`

Use it as the last of the gating PR jobs: `needs:` the build and every test job whose result should gate reuse. Jobs it does not need do not matter to `restore`.

The marker records the job: its key (`GITHUB_JOB`), numeric id and the name the jobs API shows. `restore` finds it by id or, if a re-run gave it a new one, by that exact name, so every matrix leg (`save (linux)`) and reusable workflow job (`caller / save`) is a job of its own, and a renamed job does not match. If `save` cannot look the name up (no `actions: read`), `restore` has only the id and the job key: a job with its own name, a matrix or a calling workflow then misses after a re-run.

| Input | Default | Meaning |
|---|---|---|
| `path` | empty | Optional build output, one path per line, uploaded as `<name>-<tree sha>-files`. Empty saves only the verdict |
| `version` | empty | The version the output was built with (your own, or from `expected-version`), recorded in the marker. Empty records none and uploads no output (verdict only) |
| `needs` | empty | `${{ toJSON(needs) }}`; the passed jobs are recorded in the marker |
| `name` | `build` | Artifact name prefix |
| `retention-days` | `3` | Days to keep the artifacts |
| `token` | `github.token` | Token with `actions: write`, to look up this job (read is enough for that) and delete superseded artifacts (see Storage) |

Output: `key`.

### `build-reuse/restore`

Run it on push to `main` and on `release` after a `fetch-depth: 0` checkout. **Required job permissions: `actions: read` and `pull-requests: read`** (plus `contents: read` for the checkout; `actions: write` to delete the used artifacts, see Storage). Without `actions: read` no saved run can be looked up; without `pull-requests: read` no pull request build is accepted, and a warning says so. It looks up a non-expired artifact `<name>-<tree sha>` through the REST API and accepts it only if its run was a `pull_request` run, the job that ran `save` concluded `success` (below), and the run's head repository is this repository (fork PRs never seed `main`). It then checks the saving run's head commit (below) and the marker: same tree, and if the marker records a version, the same version as the `version` input or, without it, as computed here.

| Input | Default | Meaning |
|---|---|---|
| `workflow` | required | Path of the PR workflow file that runs `save`, e.g. `.github/workflows/pr.yml`. Only runs of that workflow count, so a workflow with fewer tests cannot stand in for it |
| `path` | empty | Optional directory to download the saved output into. If set, the saved build must record a version. If the marker or output cannot be downloaded, the next candidate is tried |
| `version` | empty | The version you build this commit with, if you version it yourself. Empty uses the release bot's calculation |
| `name` | `build` | Same prefix as in `save` |
| `tag-prefix` | `v` | Prefix of release tags, to compute the version |
| `accept-events` | `pull_request` | Comma separated events the saving run may have had. A `push` run only counts when it ran on the default branch |
| `delete-after-restore` | `true` | Delete the used marker and output after a hit. Needs `actions: write` |
| `token` | `github.token` | Token with `actions: read` and `pull-requests: read` (`actions: write` to delete) |

| Output | Meaning |
|---|---|
| `hit` | `true` if the tree and version match (and the output was downloaded, if `path` is set) |
| `tests-passed` | `true` on a hit, and when a trusted green save exists for this tree but its version differs or it saved no usable output |
| `run-id` | Run the build came from; empty on a miss |
| `version` | What the saved version was compared against: the `version` input, else the release bot's version for this commit (empty if not releasable). If you version the code yourself, do not build with the release bot's value |
| `matched-version` | Version recorded by the reused run; set only on a hit, empty for a verdict-only save |
| `key` | The looked-up artifact name |

The checks per candidate run (newest first, at most 5): run of the given workflow with a successful save job, allowed event, head repository is this repository, base branch and head commit checks, marker tree and version match (a recorded version must be equal exactly), and the output downloads. Without a `version` input, the version is computed like the release bot does, including its rule that only the tip of the default branch is releasable. It needs `curl`, `jq` and `unzip` on the runner. A re-run of `save` overwrites its artifacts.

**Save job check.** `restore` lists the jobs of the run's latest attempt (`GET /repos/{repo}/actions/runs/{run_id}/jobs`) and requires the job recorded in the marker to have concluded `success`. A save job that is still running, failed, skipped or not listed is a miss. A marker without a job (saved by v3.1) needs the whole run to have concluded `success`. A failed lookup is a miss with a notice; a 403 also warns that `actions: read` is missing.

**Head commit check.** A pull request runs its own copy of the workflow file, so it could upload a marker named after somebody else's code. `restore` therefore takes the commit the saving run ran for (`head_sha`) and fetches it from `origin`. For a pull request run, `git merge-tree --write-tree HEAD^1 <head_sha>` must give exactly the tree of `HEAD`; for a `push` run, the tree of `head_sha` must be the tree of `HEAD`. A candidate that cannot be fetched, conflicts or differs is rejected with a notice and the next one is tried. This needs:

- `actions/checkout` with `fetch-depth: 0` (in every mode, verdict only included),
- credentials for `git fetch` (the checkout default `persist-credentials: true`),
- git 2.38 or newer.

**Base branch check.** A pull request into some other branch runs the workflow as merged with that branch, which may have been changed there. So a `pull_request` run counts only if both hold: at least one pull request of this repository has the run's head commit as its head, and all such pull requests go into the default branch; and no pull request from its head branch name, closed ones included, targets another branch. The first list is taken from `GET /repos/{repo}/commits/{head_sha}/pulls`; pull requests that merely contain the commit, such as ones stacked on top of it, and pull requests from forks are ignored there. A pull request that counts and whose base was changed rejects the run too, unless the run was created at least 60 seconds after the last change and so was triggered with the new base. The time that counts is when the run was created, not when it was re-run, because a re-run keeps the old base. A pull request that is itself stacked on another branch, a reused branch name or a pull request that got more commits after the saving run can therefore miss; they then build as usual. Limit: the commit lookup holds open and merged pull requests only, and the other lookup goes by branch name. Someone with write access to the repository who reuses a head commit for a second pull request into another branch, closes it unmerged or pushes more commits to it, and gets its branch name out of that lookup (for example by renaming) is not detected. Neither is a run that GitHub creates more than 60 seconds after its trigger, if the base was changed in between.

It never fails the job: on a miss or an API error `hit` is `false` and a notice says why, so the caller runs the full build. `continue-on-error` on the restore step is therefore optional.

The `release` event works the same way with the tagged commit's tree and tag. A push-to-main run may also call `save` after its own green build so a release after a non-PR push still hits; give the release job `accept-events: pull_request,push` for that. The selection logic is `build-reuse/select-artifact.sh`, tested by `tests/test-build-reuse.sh`.

## Apple signing (TestFlight and Developer ID)

Two reusable workflows build and sign Apple apps on macOS runners the caller chooses:

- `apple-ios-testflight.yml`: with `upload: true`, uploads to TestFlight (`altool --upload-app`).
- `apple-macos-developer-id.yml`: signs with Developer ID and, with `upload: true`, notarizes (`notarytool submit --wait`), staples and uploads the app, zipped with `ditto`, as a workflow artifact.

`upload: false` (the default) is a dry run: build, sign and check only.

**Two jobs** (`apple-sign.yml`, used by both). The build job archives the app unsigned; it has no secret and no environment. The sign job takes the archive, reads the entitlements files from the repository at the same commit, signs, checks and uploads. It runs nothing from the app's repository.

- The split protects the key only if the sign job gets a **fresh machine**: a hosted runner, or your own runner with its user wiped after every job.
- It protects the key, not the app: a hostile build or dependency can still get its own code signed and uploaded. It just cannot take the key.
- The unsigned archive travels as a workflow artifact, with the debug symbols and the paths of the build machine in them. **In a public repository any signed-in GitHub user can download it** until it is deleted: right after signing, or after one day if the sign job fails. Its checksum guards the transport, nothing more.

**The checks.** With `export-method: app-store-connect`, first of all and also in a dry run: `build-number` is higher than every build of the app in App Store Connect, whatever its version or platform. Before signing: the archive unpacks only inside its folder, its bundle ids are those in `entitlements`, its build number is `build-number`, and the project's build settings ask for no entitlement that `entitlements` leaves out. The `.p12` holds one distribution certificate of your team that macOS accepts, and every profile is of your team, not expired, for an app or extension in the archive and made for that certificate. After signing, all code of the exported app (extensions, frameworks, helper tools): valid signature of your team with a distribution certificate, no entitlement lost or changed and, for macOS, the hardened runtime on every program. Nothing is uploaded before that.

Signing is manual, with your certificate and profiles; Xcode never talks to your Apple account and creates nothing there. The sign job makes its own keychain under `$RUNNER_TEMP` (random password), puts it first in the user's search list and imports the certificate (`-T /usr/bin/codesign`, partition list `apple-tool:,apple:`) and Apple's public intermediate certificates, which it downloads from apple.com and compares with fixed checksums. The App Store Connect API key is used twice: to ask for the highest build number, before anything of the build is on the machine and without writing the key to the disk, and for the upload, for which it is written after all checks. By Apple's documentation the role Developer may see and upload builds. An upload counts only if `altool` ends with 0 and also says that it succeeded: it may end with 0 although Apple refused the build. A clean-up step that always runs puts the search list back and removes the keychain, the profiles, the key file and the archive.

Use a certificate made for CI alone, so that its key is on no other machine. What revoking it does depends on the kind:

- **Apple Distribution** (iOS): you cannot upload with it any more; apps already in the App Store stay. Certificate and profiles run out after about a year.
- **Developer ID** (macOS): [Apple says](https://developer.apple.com/support/developer-id/) that every app signed with it "can no longer be installed nor launch if it's already installed". Revoke one only if its key was stolen. Only the Account Holder can create one. It lasts longer than a year, and its profiles 18 years; signed apps outlive the certificate, but an app with a profile stops launching when the profile runs out.

The log shows each profile's last day.

Call them from a job on `main` or a release tag only, pinned by **full commit SHA**, with the secrets passed explicitly (no `secrets: inherit`):

```yaml
jobs:
  testflight:
    if: github.ref == 'refs/heads/main' || startsWith(github.ref, 'refs/tags/')
    permissions:
      contents: read
      actions: write # deletes the unsigned archive after signing
    uses: zannagh/versionizer/.github/workflows/apple-ios-testflight.yml@<full sha>
    with:
      build-runs-on: '"macos-15"'
      sign-runs-on: '"macos-15"'
      environment: apple-release
      scheme: MyApp
      project: MyApp.xcodeproj
      build-number: ${{ github.run_number }}
      entitlements: |
        com.example.MyApp=MyApp/MyApp.entitlements
        com.example.MyApp.Widget=none
      upload: true
    secrets:
      ASC_TEAM_ID: ${{ secrets.ASC_TEAM_ID }}
      ASC_KEY_ID: ${{ secrets.ASC_KEY_ID }}
      ASC_ISSUER_ID: ${{ secrets.ASC_ISSUER_ID }}
      ASC_KEY_P8: ${{ secrets.ASC_KEY_P8 }}
      DIST_P12: ${{ secrets.DIST_P12 }}
      DIST_P12_PASSWORD: ${{ secrets.DIST_P12_PASSWORD }}
      DIST_PROFILES: ${{ secrets.DIST_PROFILES }}
```

See `examples/apple-ios-testflight-caller.yml` for the full caller. The macOS workflow takes the same inputs except `export-method`, plus `artifact-name` and `notary-timeout`, and the `DEVID_` secrets instead of the `DIST_` ones.

| Input | Default | Meaning |
|---|---|---|
| `build-runs-on`, `sign-runs-on` | required | Runner of each job as a JSON string: `"macos-15"` or `["self-hosted","macOS"]`. `sign-runs-on` must be a fresh machine |
| `environment` | required | GitHub environment the signing job binds to. A calling job cannot set `environment:` itself, so the reusable job does; its environment secrets take precedence over the passed ones |
| `scheme` | required | Xcode scheme |
| `project` / `workspace` | `''` | Exactly one of them, relative to `working-directory` |
| `configuration` | `Release` | Build configuration |
| `export-method` (iOS only) | `app-store-connect` | Also `release-testing` or `enterprise`, which need `upload: false` |
| `xcode-version` | `''` | Empty uses the runner's selected Xcode. An absolute path (`/Applications/Xcode.app`) or a version (`/Applications/Xcode_<v>.app` must exist). Selected through `DEVELOPER_DIR`, no `sudo` |
| `xcode-minimum` | `''` | Oldest Xcode that both jobs accept, e.g. `26.1`. A runner with an older one ends the run at once; useful when `build-runs-on` may fall back to another machine |
| `build-number` | required | `CFBundleVersion` (1 to 3 dot separated integers), passed as `CURRENT_PROJECT_VERSION=<n>` to `xcodebuild archive`. Your Info.plist must use `$(CURRENT_PROJECT_VERSION)` (Xcode's default) |
| `entitlements` | required | One line for every app, extension, XPC service and system extension in the archive: `<bundle id>=<file>`, relative to `working-directory`, or `<bundle id>=none`. A command line tool with entitlements by its path inside the app. Fills in `AppIdentifierPrefix`, `TeamIdentifierPrefix`, `CFBundleIdentifier` and `PRODUCT_BUNDLE_IDENTIFIER`; any other variable fails |
| `working-directory` | `.` | Directory of the project or workspace |
| `artifact-name` (macOS only) | `<scheme>-<build-number>` | Name of the uploaded artifact |
| `upload` | `false` | See above |
| `timeout-minutes` | `60` | Limit of each of the two jobs. If your runner ends jobs by itself after some time, stay a few minutes below it, or the clean-up does not run |
| `notary-timeout` (macOS only) | `30m` | How long `notarytool` waits; must fit into `timeout-minutes` |

| Secret | Meaning |
|---|---|
| `ASC_TEAM_ID` | Apple team ID. Not confidential, every signed app shows it; as a secret it stays out of the logs. The build job does not get it, so an Info.plist cannot use `$(DEVELOPMENT_TEAM)` |
| `ASC_KEY_ID`, `ASC_ISSUER_ID` | App Store Connect API key ID and issuer ID; not needed for a dry run with another export method than `app-store-connect` |
| `ASC_KEY_P8` | Base64 of the `.p8` key; written to `$RUNNER_TEMP` with mode 600, for the upload only |
| `DIST_P12`, `DIST_P12_PASSWORD` (iOS) | Base64 of a `.p12` with one Apple Distribution certificate and its private key, and its password. Make it with `/usr/bin/openssl`: the import may refuse one made by OpenSSL 3 |
| `DIST_PROFILES` (iOS) | One line for every app and extension: base64 of its profile (`base64 -i <file>`), made for that certificate |
| `DEVID_P12`, `DEVID_P12_PASSWORD` (macOS) | The same with a Developer ID Application certificate |
| `DEVID_PROFILES` (macOS, optional) | Only for apps with entitlements that need a profile |

Each secret is set only in the env of the steps that use it. The job fails at once if `github.event_name` starts with `pull_request`, if the repository is a fork (`github.event.repository.fork`), or if a `workflow_run` was triggered from another repository (`github.event.workflow_run.head_repository`). Guard the calling job with an environment that only `main` and release tags may deploy to.

Runner requirements:

- **One job at a time per runner user.** Jobs running as the same user can read each other's process arguments (keychain and `.p12` passwords) and `$RUNNER_TEMP`, and race on the user's keychain search list.
- No keychain may carry over between jobs (own home per job, or wiped afterwards).
- The sign job must reach `www.apple.com`, `api.appstoreconnect.apple.com` and, for the upload, Apple's other servers.
- On runners whose job sandbox blocks `launchservicesd` or `mds`, the same dry run shows whether `xcodebuild -exportArchive` and `notarytool` need them.

`environment` must name an existing environment that holds the secrets. A misspelled name makes GitHub create a new environment with no protection rules (and no secrets). Name the branches that may deploy ("Selected branches and tags"). Do not choose "Protected branches only": it goes by branch protection rules, and [if the repository has none, every branch may deploy](https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments).

## NuGet Package (Local .NET Versioning)

The `Versionizer` NuGet package provides automatic GitVersion-based versioning that works in **every** .NET build environment — `dotnet build`, Visual Studio (any version), Rider, VSCode. Unlike `GitVersion.MsBuild`, it uses the CLI tool instead of a managed MSBuild task assembly, so there are no IDE compatibility issues.

### Quick Start

```xml
<PackageReference Include="Versionizer" Version="1.0.0" PrivateAssets="all" />
```

That's it. On `dotnet build --configuration Release`, your project is versioned automatically from git history. Add `.gitversion.done` to your `.gitignore`.

### How It Works

1. **Debug builds** skip GitVersion entirely and use `0.0.1-dev` — no git overhead during development.
2. **Release builds** run `dotnet gitversion`, cache the JSON output in `.gitversion.done` (keyed by HEAD SHA), and reuse it across all projects in the solution until HEAD changes.
3. `gitversion.tool` is auto-installed globally if not found.

### Properties Set

| MSBuild Property | GitVersion Source |
|-----------------|-------------------|
| `Version` | `FullSemVer` |
| `AssemblyVersion` | `AssemblySemVer` |
| `FileVersion` | `AssemblySemFileVer` |
| `InformationalVersion` | `InformationalVersion` |
| `ApplicationVersion` | `AssemblySemFileVer` (for ClickOnce) |
| `ApplicationRevision` | `0` |

### Configuration

| MSBuild Property | Default | Description |
|-----------------|---------|-------------|
| `VersionizerEnabled` | `true` | Set to `false` to disable for a specific project |
| `VersionizerDebugVersion` | `0.0.1-dev` | Version string used in Debug builds |
| `RepositoryRoot` | *(auto-detected)* | Override if auto-detection fails |

```xml
<!-- Disable for a specific project -->
<PropertyGroup>
  <VersionizerEnabled>false</VersionizerEnabled>
</PropertyGroup>
```

### Manual Import (without NuGet)

If you prefer not to use the NuGet package, copy `msbuild/GlobalVersioning.targets` into your project's `build/` directory and import it in `Directory.Build.props`:

```xml
<Project>
  <Import Project="build/GlobalVersioning.targets" />
</Project>
```

### Building the Package

```bash
cd nuget
dotnet pack -c Release
# Output: bin/Release/Versionizer.1.0.0.nupkg
```

---

## Example GitVersion Configurations

Two example `GitVersion.yml` files are provided under `examples/`:

### ContinuousDeployment (`examples/gitversion-continuous-deployment.yml`)

Best for projects that auto-deploy from main. Every commit to main gets a unique prerelease version (e.g. `1.0.1-pre.5`). Tagged commits produce stable versions.

- Version bumps via merge commit messages: `+semver: major`, `+semver: minor`, `+semver: patch`
- Only merge messages trigger increments (`MergeMessageOnly`)
- Prerelease label: `pre`

### ContinuousDelivery (`examples/gitversion-continuous-delivery.yml`)

Best for .NET projects with manual release gating. Main branch produces stable versions when tagged. Includes .NET-specific assembly versioning formats.

- PRs get `ci` label, unknown branches get `preview`
- Assembly versioning: `Major.Minor.Patch.WeightedPreReleaseNumber`
- Ignores `GitVersion.yml` changes in version calculation

---

## Full Workflow Examples

### Java/Kotlin (Gradle)

```yaml
jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
        with:
          fetch-depth: 0

      - uses: zannagh/versionizer/setup-gradle-env@v2

      - uses: zannagh/versionizer/calculate-version@v2
        id: version

      - uses: zannagh/versionizer/check-release@v2
        id: release-check
        with:
          event-name: ${{ github.event_name }}

      - uses: zannagh/versionizer/determine-version@v2
        id: mod-ver
        with:
          is-manual-release: ${{ steps.release-check.outputs.is_manual_release }}
          release-tag-name: ${{ github.event.release.tag_name }}
          release-prerelease: ${{ github.event.release.prerelease }}
          semver: ${{ steps.version.outputs.majorMinorPatch }}
          prerelease-number: ${{ steps.version.outputs.preReleaseNumber }}
          commits-since: ${{ steps.version.outputs.commitsSinceVersionSource }}

      - run: |
          ./gradlew build \
            -PsemVer="${{ steps.mod-ver.outputs.version }}" \
            -Pprerelease="${{ steps.mod-ver.outputs.is_prerelease }}"
```

### .NET

```yaml
jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
        with:
          fetch-depth: 0

      - uses: zannagh/versionizer/setup-dotnet-env@v2
        with:
          nuget-source-url: https://nuget.pkg.github.com/my-org/index.json
          nuget-auth-token: ${{ secrets.PACKAGES_READ_PAT }}

      - run: dotnet build --configuration Release
      # Version is automatically set by GlobalVersioning.targets
      # (imported in Directory.Build.props)
```
