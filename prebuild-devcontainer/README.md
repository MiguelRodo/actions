# Pre-build Dev Container Action

**Pre-build Dev Container** is a composite GitHub Action that speeds up Dev Container startup times. It builds your `.devcontainer/Dockerfile` using intelligent caching, tags it with a specified version (or automatically bumps the version), pushes it to a container registry, and optionally generates a `prebuild/devcontainer.json` for instant loads.

## Quick Start

Copy [`examples/prebuild-devcontainer.yml`](../examples/prebuild-devcontainer.yml) into `.github/workflows/prebuild-devcontainer.yml`. It supports tag-triggered builds plus manual `version` or `bump_type` releases.

<!-- action-outputs:start -->
<!-- Generated from prebuild-devcontainer/action.yml by scripts/generate-action-docs.py. Do not edit this block manually. -->
## Outputs

| Output | Description |
| --- | --- |
| `image_name` | Full image name without tag (e.g. 'ghcr.io/owner/repo-main'). |
| `image_tag` | Primary image tag that was built and pushed (e.g. 'v1.2.3'). |
| `image_ref` | Full image reference including tag (e.g. 'ghcr.io/owner/repo-main:v1.2.3'). |
| `alias_tags` | Comma-separated list of SemVer alias tags that were also pushed (e.g. 'v1.2,v1'). |
<!-- action-outputs:end -->

## Permissions

The calling workflow needs the following permissions:

| Permission | Why it is needed |
| --- | --- |
| `contents: write` | Push the updated `prebuild/devcontainer.json` back to the repository. |
| `packages: write` | Push the built container image to the GitHub Container Registry (GHCR) and query packages for version checks. |

```yaml
permissions:
  contents: write
  packages: write

```

> **Version pinning:** For stricter supply-chain security, pin to a specific commit SHA instead of a floating tag:
> ```yaml
> uses: MiguelRodo/actions/prebuild-devcontainer@<full-commit-sha>
> 
> ```
> 
> 

<!-- action-inputs:start -->
<!-- Generated from prebuild-devcontainer/action.yml by scripts/generate-action-docs.py. Do not edit this block manually. -->
## Inputs

| Input | Description | Required | Default |
| --- | --- | :---: | --- |
| `github_token` | Token for logging into the container registry and pushing commits. | Yes | — |
| `target_branch` | Branch to use for image naming and pushing. Overrides the triggering branch or tag prefix if provided. | No | `""` |
| `no_cache` | Disable Docker cache during build (true/false). | No | `false` |
| `create_prebuild_json` | Generate, commit, and push the prebuild devcontainer.json (true/false). | No | `false` |
| `devcontainer_path` | Path to the .devcontainer directory, relative to the repo root. | No | `.devcontainer` |
| `image_name` | Full image name without tag (e.g. 'ghcr.io/myorg/myimage'). Defaults to '{registry}/{repo}-{branch}'. | No | `""` |
| `registry` | Container registry URL. | No | `ghcr.io` |
| `registry_username` | Username for registry login. Defaults to the repository owner. | No | `""` |
| `version_force` | When 'true', skip the version progression check and push the specified version as-is, even if it is more than one increment ahead of (or behind) the previous image version. | No | `false` |
| `version` | Exact version to set (e.g. v1.2.3 or main-v1.2.3). Cannot be set together with bump_type. Whitespace is ignored and case is insensitive. | No | `""` |
| `bump_type` | Version component to bump (major \| minor \| patch). Cannot be set together with version. Whitespace is ignored and case is insensitive. | No | `""` |
| `inject_build_info` | Inject imageVersion into the MiguelRodo/DevContainerFeatures/build-info feature if it is present in devcontainer.json (true/false). | No | `true` |
<!-- action-inputs:end -->

## Intelligent Caching

To drastically reduce build times, this action automatically identifies the best layer cache to pull from your container registry.
It falls back gracefully in the following order:

1. The `latest` tag.
2. The immediately preceding SemVer tag (if bumping or providing a new version).
3. The most recently created tag in the registry.

## Image name and tag-triggered builds

The image is `{registry}/{owner}/{repo}-{branch}` unless `image_name` is set. The branch is `target_branch`, otherwise the triggering branch. For a tag push without `target_branch` or `image_name`:

| Pushed tag | Image | Primary tag |
| --- | --- | --- |
| `vX.Y.Z` (e.g. `v1.2.3`) | `…-main` | `v1.2.3` |
| `{branch}-vX.Y.Z` (e.g. `python-v1.0.0`) | `…-python` | `v1.0.0` |

Plain version tags always target a branch named `main`, even if the repository has a different default branch. For a branch such as `master`, push `master-v1.2.3`. Use a `**-v*` tag filter for branch names containing slashes. The image suffix replaces each slash with a hyphen.

The tagged commit must be on that branch. Otherwise the build stops before anything is published, so a tag on another branch's commit cannot overwrite that branch's image. To publish a different branch, run the workflow manually with `target_branch`.

## Serialize publishes

Use the same job concurrency group for every workflow that publishes to the same image in this repository. The action reads the registry before building. Overlapping runs can both decide to move an alias and the older release can finish last. Include manual runs and tag pushes in the same queue.

```yaml
jobs:
  build:
    concurrency:
      group: prebuild-devcontainer
      queue: max
    runs-on: ubuntu-latest
    # Add checkout and prebuild steps here.
```

GitHub scopes concurrency groups to a repository. If multiple repositories publish the same image, coordinate them through one publishing workflow.

## SemVer Alias Tags

A release tag also moves alias tags so callers can pin a patch (`v1.2.3`), minor (`v1.2`) or major (`v1`) version:

| Primary tag | Alias tags created |
| --- | --- |
| `vX.Y.Z` (e.g. `v1.2.3`) | `v1.2`, `v1` and `latest` |
| `{prefix}-vX.Y.Z` (e.g. `main-v1.2.3` set through `version`) | `main-v1.2`, `main-v1` and `latest` |
| Any other format (e.g. `v2.0.0-rc1`) | *(none)* |

Major and minor aliases compare releases with the same prefix. The shared `latest` tag compares full releases across all prefixes on the image. For example, a forced `v1.17.1` after `v1.18.0` moves `v1.17` but leaves `v1` and `latest` on `v1.18.0`.

## Version Progression Check

When the image tag is a SemVer tag, the action queries the registry for existing image versions and verifies that the new version is exactly **one major, minor, or patch increment** ahead of the previous one. This prevents accidental large version jumps or downgrades.

The check is automatically **skipped** when:

* The tag is not a SemVer tag (e.g., `latest`).
* No previous image exists in the registry yet.

Set `version_force: 'true'` to bypass the check entirely.

The action reads all GHCR version pages or uses `skopeo list-tags` for other registries. Failed reads and invalid responses stop the build, even with `version_force`. Two initial GHCR 404 responses or a registry reporting an unknown repository are treated as a new package. Bumps start from `v0.0.0` when there are no full unprefixed releases.

## Examples

### Bump version automatically

The action can calculate the next version from the newest unprefixed release tag already in the container registry.

```yaml
      - name: Run Dev Container Prebuild
        uses: MiguelRodo/actions/prebuild-devcontainer@8ede6058c59d4df85f54b1be74bceba971a734d2 # v4 implementation
        with:
          github_token: ${{ secrets.GITHUB_TOKEN }}
          bump_type: 'patch' # Will increment v1.2.3 to v1.2.4

```

### Manual trigger with an exact version

```yaml
      - name: Run Dev Container Prebuild
        uses: MiguelRodo/actions/prebuild-devcontainer@8ede6058c59d4df85f54b1be74bceba971a734d2 # v4 implementation
        with:
          github_token: ${{ secrets.GITHUB_TOKEN }}
          version: 'v2.0.0'

```

### Custom image name

```yaml
      - name: Run Dev Container Prebuild
        uses: MiguelRodo/actions/prebuild-devcontainer@8ede6058c59d4df85f54b1be74bceba971a734d2 # v4 implementation
        with:
          github_token: ${{ secrets.GITHUB_TOKEN }}
          image_name: 'ghcr.io/myorg/my-devcontainer'

```

### Non-default devcontainer path

```yaml
      - name: Run Dev Container Prebuild
        uses: MiguelRodo/actions/prebuild-devcontainer@8ede6058c59d4df85f54b1be74bceba971a734d2 # v4 implementation
        with:
          github_token: ${{ secrets.GITHUB_TOKEN }}
          devcontainer_path: 'src/.devcontainer'

```

### Using a non-GitHub container registry

When using a custom `image_name`, the `registry` input is only used for login—it is not automatically prepended to the image name. Ensure they match.

```yaml
      - name: Run Dev Container Prebuild
        uses: MiguelRodo/actions/prebuild-devcontainer@8ede6058c59d4df85f54b1be74bceba971a734d2 # v4 implementation
        with:
          github_token: ${{ secrets.REGISTRY_TOKEN }}
          registry: 'registry.example.com'
          registry_username: 'my-username'
          image_name: '[registry.example.com/myorg/my-devcontainer](https://registry.example.com/myorg/my-devcontainer)'
```

## Smart Metadata Injection (`build-info`)

This Action features native integration with the `ghcr.io/MiguelRodo/DevContainerFeatures/build-info` devcontainer feature.

When `inject_build_info` is `true` (the default), the Action safely parses your `.devcontainer/devcontainer.json`.
If it detects that you have included the `build-info` feature, it temporarily injects the dynamically calculated `imageVersion` into the configuration directly prior to the build.

This provides the command `/usr/local/bin/container-info` inside the container, which outputs the build details in this format:

```text
--------------------------------------------------
🚀 DevContainer Release Information
--------------------------------------------------
Version: v1.2.3
Built On: 2026-06-12T14:36:22Z
--------------------------------------------------
```

Note that the devcontainer.json file is reverted to its state when the imageVersion option was not injected, immediately after the build.
