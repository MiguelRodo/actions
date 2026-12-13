# APT Repository Prune Action

Composite action for pruning superseded `.deb` package versions from a GitHub-hosted apt repository.  The action rewrites the full Git history of the target repository so that removed binaries are no longer reachable from any commit—not just the tip—then regenerates the apt metadata and force-pushes the result.  GitHub may retain unreachable objects for some time (for example through forks, pull request refs or cached views), so do not rely on pruning to remove sensitive content.

The action is designed for repositories that are managed by the [go-version-release](../go-version-release) action in this repository; it validates the expected `pool/main/` and `dists/stable/` structure before proceeding.

> [!IMPORTANT]
> Because history is rewritten every run requires a **force-push**.  Ensure the default branch does **not** have force-push protection enabled (or that the token used has bypass permission).
>
> The workflow must grant **`contents: write`** permission so the token can push the rewritten history.
>
> This action supports **Linux runners only**.  Use `ubuntu-latest` or another Linux runner.

## Archive requirements

**Before upgrading**, add `archive_repositories` to the caller. Map each Debian package name to the GitHub repository that publishes it. Keep the original asset filename in APT. Select an action commit that includes this check. Older pins do not enforce it.

For every removal candidate, the action looks up the published `vX.Y.Z` release, ignoring the Debian epoch and revision when choosing the release tag. It downloads the uploaded asset with the exact same filename and compares the SHA-256 of its bytes against the local package. This checks the entire file, including its package metadata and architecture. It also checks the Git history for different contents under the same path.

If any check fails, the whole run fails before the rewrite. Every package stays in place. Check the named asset and restore a missing upstream release or add the package version to `keep` while investigating. A successful check proves availability at prune time. Protect upstream assets against future deletion separately.

The GitHub CLI reads releases using the workflow's GitHub token. Public upstream releases are supported. If a release is inaccessible the run stops. An empty plan still checks that the map is present and well formed, but makes no release requests.

## Usage

### With an encrypted GPG signing key

```yaml
name: Prune APT Repository

on:
  workflow_dispatch:
    inputs:
      retention:
        description: 'Versions to retain for each package and architecture.'
        required: false
        type: choice
        default: latest-per-major
        options:
          - latest-per-major
          - latest-per-minor
          - latest
  schedule:
    - cron: '0 3 * * 0'   # weekly on Sunday at 03:00 UTC

jobs:
  prune:
    runs-on: ubuntu-latest
    permissions:
      contents: write
    steps:
      - uses: MiguelRodo/actions/apt-repo-prune@8ede6058c59d4df85f54b1be74bceba971a734d2 # v4 implementation
        with:
          token: ${{ secrets.GITHUB_TOKEN }}
          archive_repositories: |
            pj=MiguelRodo/pj
            projects=MiguelRodo/github-projects-skill
            repos=MiguelRodo/repos
            setupmjr=MiguelRodo/setupmjr
          retention: ${{ inputs.retention || 'latest-per-major' }}
          # Optional: versions that consumers pin and must never be pruned.
          keep: |
            setupmjr=0.10.0
          apt_signing_key: ${{ secrets.APT_SIGNING_KEY }}
          apt_signing_key_passphrase: ${{ secrets.APT_SIGNING_KEY_PASSPHRASE }}
```

### With an unencrypted GPG signing key (no passphrase)

```yaml
name: Prune APT Repository

on:
  workflow_dispatch:
    inputs:
      retention:
        description: 'Versions to retain for each package and architecture.'
        required: false
        type: choice
        default: latest-per-major
        options:
          - latest-per-major
          - latest-per-minor
          - latest
  schedule:
    - cron: '0 3 * * 0'   # weekly on Sunday at 03:00 UTC

jobs:
  prune:
    runs-on: ubuntu-latest
    permissions:
      contents: write
    steps:
      - uses: MiguelRodo/actions/apt-repo-prune@8ede6058c59d4df85f54b1be74bceba971a734d2 # v4 implementation
        with:
          token: ${{ secrets.GITHUB_TOKEN }}
          archive_repositories: |
            pj=MiguelRodo/pj
            projects=MiguelRodo/github-projects-skill
            repos=MiguelRodo/repos
            setupmjr=MiguelRodo/setupmjr
          retention: ${{ inputs.retention || 'latest-per-major' }}
          apt_signing_key: ${{ secrets.APT_SIGNING_KEY }}
          # apt_signing_key_passphrase is omitted — unencrypted keys do not need it
```

<!-- action-inputs:start -->
<!-- Generated from apt-repo-prune/action.yml by scripts/generate-action-docs.py. Do not edit this block manually. -->
## Inputs

| Input | Description | Required | Default |
| --- | --- | :---: | --- |
| `token` | GitHub token with contents: write permission on the current repository. | Yes | — |
| `retention` | Version retention policy (case-insensitive). 'latest' – keep only the newest version per (package, arch) pair. 'latest-per-minor' – keep the highest patch release for each major.minor series. 'latest-per-major' (default) – keep the highest minor.patch release for each major series. | No | `latest-per-major` |
| `keep` | Optional newline- or comma-separated package=version entries that are never pruned (for example versions pinned by consumers). Versions must match the package's Debian Version field exactly, including any epoch. | No | `""` |
| `archive_repositories` | Upstream GitHub Releases for each Debian package, one package=owner/repository per line. Pruning stops if any removal candidate lacks a verified archive. | Yes | — |
| `apt_signing_key` | Optional ASCII-armored GPG private key for signing the regenerated apt metadata. Required when the repository already has InRelease or Release.gpg; the prune fails rather than publish unsigned metadata for a signed repository. | No | `""` |
| `apt_signing_key_passphrase` | Optional passphrase for apt_signing_key. | No | `""` |
<!-- action-inputs:end -->

## How it works

1. **Clone** – The current repository is cloned with its full history using the provided token for authentication.
2. **Validate structure** – The action checks that `pool/main/` and `dists/stable/` exist (the layout produced by `go-version-release`).
3. **Select files to remove** – `scripts/apt-prune-select-versions.sh` reads every `.deb` file via `dpkg-deb`, groups versions by `(package, arch)`, and outputs the relative paths of files that fall outside the retention window.  Versions listed in `keep` are skipped entirely: they are never removed and do not count towards retention.
4. **Verify archives** – Validate the repository map. If the plan is empty, exit without downloads or signing. Otherwise check every candidate against the mapped upstream release and its Git history.
5. **Check signing** – Stop before rewriting history if the repository already has `dists/stable/InRelease` or `Release.gpg` and no `apt_signing_key` was supplied.
6. **Rewrite history** – [`git filter-repo`](https://github.com/newren/git-filter-repo) removes the selected files from every commit, including the root commit when it contains target files (which will change the root commit SHA).
7. **Regenerate metadata** – `Packages`, `Packages.gz`, and `Release` are rebuilt from the remaining `.deb` files.  When `apt_signing_key` is supplied, `InRelease` (clearsigned) and `Release.gpg` (detached signature) are also regenerated.
8. **Force-push with a lease** – The rewritten history is pushed to the repository's default branch with `--force-with-lease` against the commit that was cloned.  If another workflow publishes a package in the meantime the push is rejected and the run fails without discarding that package; run the prune again afterwards.

## Notes

- The action requires `gh`, `jq`, `sha256sum`, `dpkg-deb`, `dpkg-scanpackages`, and `apt-ftparchive` to be available on the runner.  These are pre-installed on `ubuntu-latest`.
- `git-filter-repo` is installed automatically via `pip` if it is not already present.
- Only `.deb` files with plain `X.Y.Z` upstream versions are considered, optionally with an epoch (`1:2.0.0`) and a Debian revision starting with a digit (`2.0.0-1`).  Other versions, such as `2.0.0-rc1`, are left untouched.  Versions are compared with `dpkg --compare-versions` including the epoch; the epoch is ignored only when grouping versions into major or minor series.
- `keep` entries are `package=version`, separated by newlines or commas, and apply to every architecture.  The version must match the package's `Version` field exactly, including any epoch.
- Each package architecture is evaluated independently, so you can have `amd64` at version `2.1.0` while `arm64` is still at `2.0.0` and both will be treated separately.

## Recovering older packages

The publisher records the package, version, architecture, upstream tag and source commit,
file size and SHA-256 in `archive.json`. A publication starts as `unverified`. Before
rewriting history, pruning appends a `verified` observation for each package whose
upstream bytes it checked, including older packages without a publication record.
The action regenerates `ARCHIVE.md` in the same push. Keep both files in the repository.
Before recording a package, the action checks its path, package name, version,
architecture, size and digest against the same entry in the APT index.
Both paths require Python 3.11 or newer. A corrupt ledger or a conflicting published
digest stops the push.

To restore a package, select the verified entry for the exact version and architecture
in a trusted checkout. Download its versioned asset and compare its SHA-256 with that
entry before installing it. A mutable release can change or disappear after verification.
The ledger records evidence and cannot restore missing bytes on its own.
