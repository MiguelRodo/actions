# APT Repository Prune Action

Composite action for pruning superseded `.deb` package versions from a GitHub-hosted apt repository.  The action rewrites the full Git history of the target repository so that removed binaries are no longer reachable from any commit—not just the tip—then regenerates the apt metadata and force-pushes the result.  GitHub may retain unreachable objects for some time (for example through forks, pull request refs or cached views), so do not rely on pruning to remove sensitive content.

The action is designed for repositories that are managed by the [go-version-release](../go-version-release) action in this repository; it validates the expected `pool/main/` and `dists/stable/` structure before proceeding.

> [!IMPORTANT]
> Because history is rewritten every run requires a **force-push**.  Ensure the default branch does **not** have force-push protection enabled (or that the token used has bypass permission).
>
> The workflow must grant **`contents: write`** permission so the token can push the rewritten history.
>
> This action supports **Linux runners only**.  Use `ubuntu-latest` or another Linux runner.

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
      - uses: MiguelRodo/actions/apt-repo-prune@v3
        with:
          token: ${{ secrets.GITHUB_TOKEN }}
          retention: ${{ inputs.retention || 'latest-per-major' }}
          # Optional: versions that consumers pin and must never be pruned.
          keep: |
            mytool=1.4.2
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
      - uses: MiguelRodo/actions/apt-repo-prune@v3
        with:
          token: ${{ secrets.GITHUB_TOKEN }}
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
| `apt_signing_key` | Optional ASCII-armored GPG private key for signing the regenerated apt metadata. Required when the repository already has InRelease or Release.gpg; the prune fails rather than publish unsigned metadata for a signed repository. | No | `""` |
| `apt_signing_key_passphrase` | Optional passphrase for apt_signing_key. | No | `""` |
<!-- action-inputs:end -->

## How it works

1. **Clone** – The current repository is cloned with its full history using the provided token for authentication.
2. **Validate structure** – The action checks that `pool/main/` and `dists/stable/` exist (the layout produced by `go-version-release`).
3. **Select files to remove** – `scripts/apt-prune-select-versions.sh` reads every `.deb` file via `dpkg-deb`, groups versions by `(package, arch)`, and outputs the relative paths of files that fall outside the retention window.  Versions listed in `keep` are skipped entirely: they are never removed and do not count towards retention.
4. **Check signing** – If the repository already has `dists/stable/InRelease` or `Release.gpg` and no `apt_signing_key` is supplied, the action fails before rewriting anything rather than publish unsigned metadata for a signed repository.
5. **Rewrite history** – [`git filter-repo`](https://github.com/newren/git-filter-repo) removes the selected files from every commit, including the root commit when it contains target files (which will change the root commit SHA).
6. **Regenerate metadata** – `Packages`, `Packages.gz`, and `Release` are rebuilt from the remaining `.deb` files.  When `apt_signing_key` is supplied, `InRelease` (clearsigned) and `Release.gpg` (detached signature) are also regenerated.
7. **Force-push with a lease** – The rewritten history is pushed to the repository's default branch with `--force-with-lease` against the commit that was cloned.  If another workflow publishes a package in the meantime the push is rejected and the run fails without discarding that package; run the prune again afterwards.

## Notes

- The action requires `dpkg-deb`, `dpkg-scanpackages`, and `apt-ftparchive` to be available on the runner.  These are pre-installed on `ubuntu-latest`.
- `git-filter-repo` is installed automatically via `pip` if it is not already present.
- Only `.deb` files with plain `X.Y.Z` upstream versions are considered, optionally with an epoch (`1:2.0.0`) and a Debian revision starting with a digit (`2.0.0-1`).  Other versions, such as `2.0.0-rc1`, are left untouched.  Versions are compared with `dpkg --compare-versions` including the epoch; the epoch is ignored only when grouping versions into major or minor series.
- `keep` entries are `package=version`, separated by newlines or commas, and apply to every architecture.  The version must match the package's `Version` field exactly, including any epoch.
- Each package architecture is evaluated independently, so you can have `amd64` at version `2.1.0` while `arm64` is still at `2.0.0` and both will be treated separately.
