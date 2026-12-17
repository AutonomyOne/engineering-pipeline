# engineering-pipeline

Reusable GitHub Actions workflows, composite actions and scripts for a three-branch delivery pipeline (`dev`, `staging`, `main`). Everything works for SHA-1 and SHA-256 repositories and never uses `actions/checkout`.

## Pinning

Call everything at a full commit SHA, with the release in a comment:

```yaml
uses: AutonomyOne/engineering-pipeline/.github/workflows/promote.yml@<full-commit-sha> # vX.Y.Z
```

A called workflow fetches its own scripts at the same commit, so one pin covers the workflow, the scripts and the release tooling.

## Reusable workflows

All run on `ubuntu-26.04`. The caller's job must grant at least the permissions listed.

### `promote.yml`

Merges a promotion pull request (`dev` to `staging`, or `staging` to `main`) by fast-forward, after checking its merge state, approval (for `main`) and required check on the exact commit.

| Input | Default | |
|---|---|---|
| `pr` | required | Pull request number |
| `required-check` | `lint-and-test` | Check that must have passed on the commit |

Secrets: `app-id`, `app-private-key` (a GitHub App that is allowed to push to the three branches).
Permissions: `contents: read`, `pull-requests: read`, `checks: read`.

Set `concurrency` in the caller's workflow, not in the job that calls this one. The same group in both deadlocks.

```yaml
name: Promote
on:
  workflow_dispatch:
    inputs:
      pr:
        type: number
        required: true
concurrency:
  group: promote
  cancel-in-progress: false
permissions:
  contents: read
  pull-requests: read
  checks: read
jobs:
  promote:
    uses: AutonomyOne/engineering-pipeline/.github/workflows/promote.yml@<full-commit-sha> # vX.Y.Z
    with:
      # A workflow_dispatch number input arrives as a string.
      pr: ${{ fromJSON(inputs.pr) }}
    secrets:
      app-id: ${{ secrets.APP_ID }}
      app-private-key: ${{ secrets.APP_PRIVATE_KEY }}
```

### `promote-trigger.yml`

When a `staging` to `main` pull request is approved, starts the caller's promote workflow on `main`.

| Input | Default | |
|---|---|---|
| `workflow` | `promote.yml` | File name of the workflow to start |

Permissions: `actions: write`.

```yaml
name: Promote trigger
on:
  pull_request_review:
    types: [submitted]
permissions:
  actions: write
jobs:
  trigger:
    uses: AutonomyOne/engineering-pipeline/.github/workflows/promote-trigger.yml@<full-commit-sha> # vX.Y.Z
```

### `release.yml`

Runs semantic-release in the calling repository: a tag and a GitHub Release, never a commit. Uses the caller's `.releaserc*` or `release.config.*` if it has one, otherwise `release/releaserc.yaml` (`main`; `dev` as `alpha`; `staging` as `rc`; tags `vX.Y.Z`). Only the commit-analyzer, release-notes-generator and github plugins are installed; the npm plugin is not available.

| Input | Default | |
|---|---|---|
| `node-version` | `26` | Node.js version |

Secrets: `app-id`, `app-private-key`.
Permissions: `contents: read`.

```yaml
name: Release
on:
  push:
    branches: [dev, staging, main]
concurrency:
  group: release-${{ github.ref }}
  cancel-in-progress: false
permissions:
  contents: read
jobs:
  release:
    uses: AutonomyOne/engineering-pipeline/.github/workflows/release.yml@<full-commit-sha> # vX.Y.Z
    secrets:
      app-id: ${{ secrets.APP_ID }}
      app-private-key: ${{ secrets.APP_PRIVATE_KEY }}
```

### `selftest.yml`

Checks that a called workflow can fetch the commit it was called at, then runs `scripts/check-pr-title.sh` from it. No inputs or secrets. Permissions: `contents: read`.

## Composite actions

Use these as steps in a job of your own. Keep the job that produces your required status check in your own repository: a job inside a called workflow reports as `<caller job> / <called job>`, which is a different check name.

### `actions/checkout`

Checks out the triggering commit of the calling repository.

| Input | Default | |
|---|---|---|
| `token` | `${{ github.token }}` | Token used to fetch |
| `depth` | `shallow` | `shallow`: only the commit, detached. `full`: all branches and tags, checked out on the triggering branch |

### `actions/pr-title`

Fails unless the pull request title is a Conventional Commit header (`<type>(<scope>)!: <summary>`).

| Input | Default | |
|---|---|---|
| `title` | empty | Title to check; empty reads it from the pull request event |
| `types` | `feat\|fix\|perf\|refactor\|docs\|test\|build\|ci\|chore\|style\|revert` | Allowed types |
| `max-length` | `72` | Longest allowed title |

### `actions/pr-body-section`

Fails unless the pull request body has a `## <section-title>` section with a `- **<Heading>:** value` bullet for every required heading. A value must be non-empty, free of `<` and `>`, not `tbd`, `todo` or `???`, and at most `max-value-length` characters.

| Input | Default | |
|---|---|---|
| `section-title` | required | Title of the section |
| `headings-file` | required | One heading per line; blank lines and lines starting with `#` are ignored |
| `enum-heading` | empty | Heading whose lower-cased value must be in `enum-values-file` |
| `enum-values-file` | empty | One allowed value per line; required with `enum-heading` |
| `max-value-length` | `180` | Longest allowed value |
| `body-file` | empty | File holding the body; empty reads it from the pull request event |

### Example job

```yaml
jobs:
  lint-and-test:
    runs-on: ubuntu-26.04
    steps:
      - uses: AutonomyOne/engineering-pipeline/actions/checkout@<full-commit-sha> # vX.Y.Z
      - uses: AutonomyOne/engineering-pipeline/actions/pr-title@<full-commit-sha> # vX.Y.Z
        if: github.event_name == 'pull_request'
      - uses: AutonomyOne/engineering-pipeline/actions/pr-body-section@<full-commit-sha> # vX.Y.Z
        if: github.event_name == 'pull_request'
        with:
          section-title: Change Record
          headings-file: .github/pr-headings.txt
```

## Scripts

The scripts are plain bash and Python 3 and can be run directly. Each documents its environment in its header.

| Script | Use |
|---|---|
| `scripts/promote.sh` | Fast-forward merge of a promotion pull request. Needs `PR`, `REPO`, `GH_TOKEN`; optional `REQUIRED_CHECK`, `PROMOTE_POLL_SECONDS` |
| `scripts/check-pr-title.sh` | Conventional Commit title check. `PR_TITLE` or `GITHUB_EVENT_PATH`; optional `PR_TITLE_TYPES`, `PR_TITLE_MAX_LENGTH` |
| `scripts/check-pr-body-section.sh` | Pull request body section check. `SECTION_TITLE`, `HEADINGS_FILE`, `PR_BODY_FILE` or `GITHUB_EVENT_PATH`; optional `ENUM_HEADING`, `ENUM_VALUES_FILE`, `MAX_VALUE_LENGTH` |
| `scripts/checkout.sh` | The checkout step. `TOKEN`; optional `CHECKOUT_DEPTH` |

```bash
PR_TITLE="feat: add upload" bash scripts/check-pr-title.sh
```

## Release tooling

`release/` holds semantic-release and its three plugins at exact versions with a lockfile. The release workflow installs it with `npm ci --ignore-scripts`. To change a version, edit `release/package.json`, run `npm install --package-lock-only --ignore-scripts` in `release/`, and commit both files.

## Tests

```bash
bash tests/run.sh
shellcheck scripts/*.sh tests/*.sh
```

The tests need `bash`, `git`, `jq` and `python3`, and run on macOS and Linux. The promote tests run the real script against local git repositories in both object formats, with a stub `gh`. `.github/workflows/ci.yml` also runs actionlint and the composite actions.
