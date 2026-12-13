# R Version and Release

Sets the version in an R `DESCRIPTION` file, builds the R package as a tarball, commits the version change, creates a versioned git tag, publishes a GitHub Release containing the `.tar.gz` package artifact, and updates the floating minor (`vX.Y`), major (`vX`) and `latest` tags.

This makes it convenient for users to install that specific version (e.g. using `remotes::install_github()` or similar).

## Usage

For a manual run, either enter an exact `version` or choose a component to bump.

```yaml
name: R Version and Release

on:
  push:
    tags:
      - 'v[0-9]+.[0-9]+.[0-9]+'
  workflow_dispatch:
    inputs:
      version:
        description: 'Exact release version in X.Y.Z form (e.g. 1.2.3). Leave blank to bump a component.'
        required: false
        type: string
      bump_type:
        description: 'Component to bump. Choose none when entering an exact version.'
        required: false
        type: choice
        default: none
        options:
          - none
          - patch
          - minor
          - major
      version_force:
        description: 'Allow a non-sequential version, such as a downgrade or skipped increment.'
        required: false
        type: boolean
        default: false

# Serialize releases from all refs in this repository.
concurrency:
  group: publish-release
  queue: max

jobs:
  release:
    runs-on: ubuntu-latest
    permissions:
      contents: write
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          fetch-depth: 0
      - uses: MiguelRodo/actions/r-version-release@8ede6058c59d4df85f54b1be74bceba971a734d2 # v4 implementation
        with:
          github_token: ${{ secrets.GITHUB_TOKEN }}
          version: ${{ inputs.version }}
          bump_type: ${{ inputs.bump_type != 'none' && inputs.bump_type || '' }}
          version_force: ${{ inputs.version_force }}
```

### Recovering a partial release

A rerun checks out the original workflow commit. If the action pushed a separate version bump commit and its tag before publication failed, a rerun may miss that tag. Start a fresh manual run on the branch at the tagged commit and set `version` to the exact release version, leaving `bump_type` empty. If the branch has advanced, verify which commit the tag points to before retrying.

<!-- action-inputs:start -->
<!-- Generated from r-version-release/action.yml by scripts/generate-action-docs.py. Do not edit this block manually. -->
## Inputs

| Input | Description | Required | Default |
| --- | --- | :---: | --- |
| `github_token` | GitHub token used to publish the GitHub Release. Commits and tags are pushed with the credentials persisted by actions/checkout, not this token. | Yes | — |
| `version` | Exact release version in X.Y.Z form (e.g. 1.2.3). Leave blank to use bump_type. | No | `""` |
| `bump_type` | Version component to bump: patch, minor, or major. Leave blank when version is set. | No | `""` |
| `version_force` | Set true to allow non-sequential versions (e.g. downgrades or skipped increments). | No | `false` |
<!-- action-inputs:end -->

<!-- action-outputs:start -->
<!-- Generated from r-version-release/action.yml by scripts/generate-action-docs.py. Do not edit this block manually. -->
## Outputs

| Output | Description |
| --- | --- |
| `version` | Released version without a leading v (e.g. 1.2.3). |
| `tag` | Git tag that was created (e.g. v1.2.3). |
<!-- action-outputs:end -->

## How it works

- **Tag push:** the version comes from the pushed tag. `DESCRIPTION` must already contain that version; nothing is committed.
- **Manual run:** supply `version` or `bump_type`. The version is written to `DESCRIPTION`, the package is built, and only then is the change committed and pushed, so a build failure leaves the branch untouched. If the checked-out commit already carries a `vX.Y.Z` tag, `bump_type` reuses that version instead of bumping again.
- **Floating tags:** `vX.Y`, `vX` and `latest` move only when the release is the highest `vX.Y.Z` tag in that minor line, that major line and overall respectively. The GitHub Release is marked as latest under the same rule, so a forced backport never moves them backwards.
- **Checkout:** use `fetch-depth: 0`. The action rejects shallow checkouts even on a first release. It also fails if `origin` has release tags that the checkout lacks. Commits and tags are pushed with the credentials that `actions/checkout` persists, so keep `persist-credentials: true`. The `github_token` input only publishes the GitHub Release; a PAT passed there does not let pushes bypass branch protection.
