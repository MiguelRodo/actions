# Rust Version and Release Action

Standalone composite action for pure Rust releases. It resolves a semantic version, optionally validates strict progression from the latest semver tag, updates `Cargo.toml` and `Cargo.lock`, builds `.deb` packages natively with `cargo-deb`, commits and pushes the version bump, creates/pushes the release tag, publishes a GitHub Release, updates the floating major, minor and `latest` tags, and can also publish generated `.deb` artifacts to a separate GitHub repository as a structured apt repository.

## Usage

Copy the following to `.github/workflows/rust-version-release.yml`:

```yaml
name: Rust Version and Release

on:
  push:
    tags:
      - 'v*'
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
      rust_version:
        description: 'Rust toolchain to install (e.g. stable or 1.80.0).'
        required: false
        type: string
        default: stable
      apt_repo:
        description: 'APT target repository as owner/name; leave blank to skip APT publishing.'
        required: false
        type: string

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
      - uses: MiguelRodo/actions/rust-version-release@8ede6058c59d4df85f54b1be74bceba971a734d2 # v4 implementation
        with:
          github_token: ${{ secrets.GITHUB_TOKEN }}
          apt_repo_token: ${{ secrets.APT_REPO_TOKEN }}
          apt_signing_key: ${{ secrets.APT_SIGNING_KEY }}
          apt_signing_key_passphrase: ${{ secrets.APT_SIGNING_KEY_PASSPHRASE }}
          version: ${{ inputs.version }}
          bump_type: ${{ inputs.bump_type != 'none' && inputs.bump_type || '' }}
          version_force: ${{ inputs.version_force }}
          rust_version: ${{ inputs.rust_version }}
          apt_repo: ${{ inputs.apt_repo }}
```

> [!IMPORTANT]
> `fetch-depth: 0` on checkout is required so the action can inspect existing tags. On `workflow_dispatch`, run from a branch the checkout credentials can push to, because the version bump is committed and pushed to it.
>
> This action currently supports Linux runners only. Use a Linux runner such as `ubuntu-latest`.

<!-- action-inputs:start -->
<!-- Generated from rust-version-release/action.yml by scripts/generate-action-docs.py. Do not edit this block manually. -->
## Inputs

| Input | Description | Required | Default |
| --- | --- | :---: | --- |
| `github_token` | GitHub token for publishing the GitHub Release and default apt_repo_token; pushes to this repository use the checkout credentials. | Yes | — |
| `apt_repo_token` | Token with write access to apt_repo; defaults to github_token. | No | `""` |
| `apt_signing_key` | ASCII-armoured GPG private key for signing APT metadata; required for an already signed repository. | No | `""` |
| `apt_signing_key_passphrase` | Passphrase for apt_signing_key; leave blank for an unencrypted key. | No | `""` |
| `version` | Exact release version in X.Y.Z form (e.g. 1.2.3). Leave blank to use bump_type. | No | `""` |
| `bump_type` | Version component to bump: patch, minor, or major. Leave blank when version is set. | No | `""` |
| `version_force` | Set true to allow non-sequential versions (e.g. downgrades or skipped increments). | No | `false` |
| `rust_version` | Rust toolchain to install (e.g. stable or 1.80.0). | No | `stable` |
| `cargo_deb_version` | cargo-deb version to install with cargo install --locked. | No | `3.8.0` |
| `apt_repo` | APT target repository as owner/name; leave blank to skip APT publishing. | No | `""` |
<!-- action-inputs:end -->

<!-- action-outputs:start -->
<!-- Generated from rust-version-release/action.yml by scripts/generate-action-docs.py. Do not edit this block manually. -->
## Outputs

| Output | Description |
| --- | --- |
| `version` | Released version without a leading v (e.g. 1.2.3). |
| `tag` | Git tag that was created or reused (e.g. v1.2.3). |
<!-- action-outputs:end -->

## Version resolution

- If `bump_type` is provided, the action computes the next version from the latest
  semver tag using `scripts/apply-version-bump.sh`.
- If `version` is provided, it is used directly (after stripping optional leading `v`).
- A pushed release tag takes precedence over version inputs. A bump on an already tagged commit reuses its version.
- If both are provided, the action fails.

## Cargo version bump

The action sets the `[package]` version in `Cargo.toml` and, when `Cargo.lock` exists, runs `cargo update --workspace` so only the workspace package entries change and `cargo build --locked` still works on the tag. It then builds the packages. Only after a successful build does it commit and push `Cargo.toml` (and a tracked `Cargo.lock`) and create the tag on that commit, so a failed build leaves the branch untouched and the run can be retried.

For tag-push triggers the checkout is a detached tag, so nothing can be committed. `Cargo.toml` and any `Cargo.lock` must already be at the tag version; otherwise the action fails before building.

## Version progression guard

By default the action validates the new version against the latest previous semver tag using `scripts/check-version-progression.sh`. Set `version_force: true` to skip that guard and allow a non-sequential version.

## Tag behavior

The action creates or reuses the release tag `vX.Y.Z` and also updates floating tags:

- `vX`
- `vX.Y`
- `latest`

Each floating tag moves only for the newest release in its range. For example, releasing `v1.2.3` after `v2.0.0` can advance `v1` and `v1.2` while leaving `latest` on `v2.0.0`.

The action works for both:

- tag-driven workflows (`push.tags`, where the tag name becomes the release version and `Cargo.toml` must already match it)
- manual `workflow_dispatch` runs (where you provide `version` or `bump_type`)

The composite action is intended to run on Linux GitHub Actions runners. It validates `runner.os == Linux` before continuing because its release asset collection and APT publishing steps rely on Linux/GNU tooling.

## Release assets

The action uses `cargo-deb` to build native Debian packages directly from `Cargo.toml` metadata, placing them in `dist/`. `cargo-deb` is installed with `cargo install --locked` at the pinned `cargo_deb_version`.

All files located in `dist/` are subsequently published via the standard `softprops/action-gh-release`.

### Recommended cargo-deb setup

- `myapp_1.2.3_linux_amd64.deb`

One way to produce those artifacts is with a cargo-deb config.


## Optional apt publishing

When `apt_repo` is set, the action:

1. Finds generated `.deb` artifacts in `dist/`
2. Clones the target repository's `main` branch
3. Publishes `.deb` files under `pool/main/<bucket>/`
4. Regenerates architecture-specific `Packages` / `Packages.gz` indexes in `dists/stable/main/binary-<arch>/`
5. Regenerates `dists/stable/Release` with all detected architectures
6. When `apt_signing_key` is provided, signs the `Release` file to produce `dists/stable/InRelease` (clearsigned) and `Release.gpg` (detached ASCII-armoured signature)
7. Commits and pushes the updated apt repository contents

The same `.deb` files remain attached to the GitHub Release as downloadable assets.

Notes:

- `github_token` is used for publishing the GitHub Release and as the default `apt_repo_token`. Commits and tags pushed to the current repository use the credentials persisted by `actions/checkout`, so keep its default `persist-credentials: true`; passing a PAT as `github_token` does not change those pushes or bypass branch protection.
- For `apt_repo` clone/push operations, the action uses `apt_repo_token` when provided; otherwise it falls back to `github_token`.
- For the initial target repository described in this repo, set `apt_repo` to `MiguelRodo/apt-miguelrodo`.
- Supply `apt_signing_key` for signed repositories. Publishing without a key is supported only for unsigned repositories.
- The public key published as `KEY.gpg` in the apt repository must match the private key supplied via `apt_signing_key`. To extract the public key from your private key and commit it to the apt repository, run:
  ```sh
  gpg --export --armor <FINGERPRINT> > KEY.gpg
  ```
  where `<FINGERPRINT>` is the fingerprint of your signing key. Users should install the key into a scoped keyring and reference it with `signed-by=` in their apt source entry:
  ```sh
  # Install the repository public key (scoped — only trusted for this repo)
  sudo install -dm755 /etc/apt/keyrings
  gpg --dearmor < KEY.gpg | sudo tee /etc/apt/keyrings/myrepo.gpg > /dev/null
  ```
  Then add the source with `signed-by=` in `/etc/apt/sources.list.d/myrepo.list`:
  ```
  deb [signed-by=/etc/apt/keyrings/myrepo.gpg] https://<apt-repo-url> stable main
  ```
  This limits trust to this specific repository and avoids adding the key as globally trusted (as would be the case with `/etc/apt/trusted.gpg.d/`).

## Why use this action vs standard cargo tools?

This action adds comprehensive release workflow capabilities:

- **Version management:** resolves explicit or bumped semver versions and can enforce strict progression.
- **Cargo updates:** automatically bumps and commits `Cargo.toml` and `Cargo.lock` after a successful build.
- **Floating tags:** updates `vX`, `vX.Y` and `latest` when the version is newest in their respective ranges.
- **APT repository management:** publishes `.deb` artifacts to a full apt repository layout and can sign metadata (`Release`, `InRelease`, `Release.gpg`) with GPG.

## Debian publication history

When APT publishing is enabled, the shared publisher requires Python 3.11+.
It appends the versioned asset URL, package metadata, SHA-256 and source commit
to `archive.json` and renders `ARCHIVE.md` in the APT repository. It refuses to
overwrite a pool file with different bytes. The [prune action](../apt-repo-prune)
independently checks the upstream asset before removing a package from APT.
