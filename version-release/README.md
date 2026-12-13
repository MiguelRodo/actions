# Version and Release Action

A composite GitHub Action that:

1. Determines the release version (from a tag push, an explicit `version` input, or a `bump_type`).
2. On manual runs, sets the version in **Python** (`pyproject.toml`) and/or **R** (`DESCRIPTION`) packages to the release version and commits the change. On tag pushes it only checks that those files already match the tag. Files absent from the repository root are skipped.
3. Creates (or verifies) a versioned git tag (`vX.Y.Z`).
4. Publishes a GitHub Release with auto-generated release notes.
5. Updates the floating minor (`vX.Y`), major (`vX`) and `latest` tags (see [Floating tags](#floating-tags)).

## Quick Start

Copy [`examples/version-release.yml`](../examples/version-release.yml) into `.github/workflows/version-release.yml` and adjust the optional version inputs as needed.

## Permissions

The calling workflow needs the following permission:

| Permission | Why it is needed |
| --- | --- |
| `contents: write` | Push version-bump commits, create/update tags, and publish the GitHub Release. |

```yaml
# Serialize releases from all refs in this repository.
concurrency:
  group: publish-release
  queue: max

permissions:
  contents: write
```

Check out with `fetch-depth: 0`. The action rejects shallow checkouts even on a first release. It also fails if `origin` has release tags that the checkout lacks.

Commits and tags are pushed with the credentials that `actions/checkout` persists, so keep its default `persist-credentials: true`. The `github_token` input is only used to create the GitHub Release; passing a PAT there does not let pushes bypass branch protection. To push with another identity, give that token to `actions/checkout`.

> **Version pinning:** For stricter supply-chain security, pin to a specific commit SHA instead of a floating tag:
> ```yaml
> uses: MiguelRodo/actions/version-release@<full-commit-sha>
> ```

### Recovering a partial release

A rerun checks out the original workflow commit. If the action pushed a separate version bump commit and its tag before publication failed, a rerun may miss that tag. Start a fresh manual run on the branch at the tagged commit and set `version` to the exact release version, leaving `bump_type` empty. If the branch has advanced, verify which commit the tag points to before retrying.

<!-- action-inputs:start -->
<!-- Generated from version-release/action.yml by scripts/generate-action-docs.py. Do not edit this block manually. -->
## Inputs

| Input | Description | Required | Default |
| --- | --- | :---: | --- |
| `github_token` | GitHub token used to create the GitHub Release. Commits and tags are pushed with the credentials persisted by actions/checkout, not this token. | Yes | — |
| `version` | Exact release version in X.Y.Z form (e.g. 1.2.3). Leave blank to use bump_type. Overridden per package by python_version or r_version. | No | `""` |
| `bump_type` | Version component to bump: patch, minor, or major. Leave blank when version is set. | No | `""` |
| `python_version` | Optional exact Python version in X.Y.Z form; overrides version. | No | `""` |
| `r_version` | Optional exact R version in X.Y.Z or X.Y.Z.W form; overrides version. | No | `""` |
| `version_force` | Set true to allow non-sequential versions (e.g. downgrades or skipped increments). | No | `false` |
<!-- action-inputs:end -->

<!-- action-outputs:start -->
<!-- Generated from version-release/action.yml by scripts/generate-action-docs.py. Do not edit this block manually. -->
## Outputs

| Output | Description |
| --- | --- |
| `version` | Released version without a leading v (e.g. 1.2.3). |
| `tag` | Git tag that was created (e.g. v1.2.3). |
<!-- action-outputs:end -->

## How it works

### Trigger: tag push (`v*`)

The version is taken directly from the pushed tag (e.g. `v1.2.3` → `1.2.3`). The `version` and `bump_type` inputs are ignored. Nothing is committed: `pyproject.toml` and `DESCRIPTION`, when present, must already contain the tag version, otherwise the run fails before tagging or releasing.

### Trigger: `workflow_dispatch`

Exactly one of the following must be supplied:

- **`version`** — use an explicit version (e.g. `1.2.3`).
- **`bump_type`** — derive the new version by bumping the most recent semver git tag. If the checked-out commit already carries a `vX.Y.Z` tag, that version is reused instead of bumping again.

The resolved release version is written to `pyproject.toml` and `DESCRIPTION`. The `python_version` (X.Y.Z) and `r_version` (X.Y.Z or X.Y.Z.W) inputs override it for their respective packages.

### Version precedence (per package, manual runs)

| Priority | Source |
|---|---|
| 1 (highest) | `python_version` / `r_version` input |
| 2 | The release version (from `version` or `bump_type`) |

### Floating tags

`vX.Y`, `vX` and `latest` move to the new release only when it is the highest `vX.Y.Z` tag in that minor line, that major line and overall respectively. The GitHub Release is marked as latest under the same rule. A forced backport such as `v1.4.1` after `v2.0.0` therefore moves `v1.4` (and `v1` if it is the newest 1.x release) but leaves `latest` on `v2.0.0`.
