# Publish Quarto Site Action

A composite GitHub Action that publishes a Quarto site to the `gh-pages` branch of your repository. It only bootstraps a missing `gh-pages` branch; rendering and publishing stay delegated to Quarto.

## 📋 TL;DR

Copy [`examples/publish-quarto-site.yml`](../examples/publish-quarto-site.yml) into `.github/workflows/publish-quarto-site.yml` and adjust the optional inputs as needed.

---

## 🔐 Permissions

The calling workflow needs the following permissions:

| Permission | Why it is needed |
| --- | --- |
| `contents: write` | Push rendered output to the `gh-pages` branch. |
| `pages: write` | Required when deploying through GitHub Pages environments. |

```yaml
permissions:
  contents: write
  pages: write
```

The push to `gh-pages` uses the credentials that `actions/checkout` persists in the repository, so keep `persist-credentials` enabled (the default). The `github_token` input is only exposed to Quarto as `GITHUB_TOKEN`; passing a different token there does not change who pushes or bypass branch protection.

> **Version pinning:** For stricter supply-chain security, pin to a specific commit SHA instead of a floating tag:
> ```yaml
> uses: MiguelRodo/actions/publish-quarto-site@<full-commit-sha>
> ```

---

## ⚠️ The action owns `gh-pages`

Each publish replaces the whole `gh-pages` tree with the rendered site and force-pushes it.

* Do not keep anything else on `gh-pages`, such as another site or an APT repository: it is deleted on the next publish.
* A custom domain `CNAME` must be a Quarto project resource (for example `resources: [CNAME]` in `_quarto.yml`), or it is removed.
* Any other commit to `gh-pages` is overwritten. Two concurrent runs both force-push and the last to finish wins, so use the same fixed concurrency group for all branches and workflows that publish this site.

```yaml
concurrency:
  group: publish-gh-pages
  cancel-in-progress: true
```

---

<!-- action-inputs:start -->
<!-- Generated from publish-quarto-site/action.yml by scripts/generate-action-docs.py. Do not edit this block manually. -->
## 🔧 Inputs

| Input | Description | Required | Default |
| --- | --- | :---: | --- |
| `github_token` | Token exposed to Quarto as GITHUB_TOKEN. Pushes to gh-pages use the credentials persisted by actions/checkout, so keep persist-credentials enabled; this token does not change who pushes. | Yes | — |
| `path` | Path to the Quarto project to publish. | No | `.` |
| `setup_r` | Whether to install R and set up R dependencies before rendering. | No | `false` |
| `setup_python` | Whether to install Python and set up Python dependencies before rendering. | No | `false` |
| `quarto_version` | Quarto version to install on Linux and macOS, for example 1.11.9. Use release for the newest release at run time. | No | `1.11.9` |
<!-- action-inputs:end -->

## ⚙️ How It Works

1. Creates a minimal empty `gh-pages` branch only when the remote does not already have one. Quarto's non-interactive GitHub Actions path requires that branch to exist.
2. Optionally installs R when `setup_r` is enabled, plus the dependencies in `DESCRIPTION` when `path` contains one (otherwise it skips them with a notice).
3. Optionally installs Python when `setup_python` is enabled, plus `requirements.txt` or the `pyproject.toml` project in `path` when present.
4. On Linux and macOS, installs the Quarto version in `quarto_version` via [`quarto-dev/quarto-actions/setup@v2`](https://github.com/quarto-dev/quarto-actions). Set it to `release` to take the newest release at run time. On Windows the upstream installer uses Scoop and ignores the version input.
5. Publishes via [`quarto-dev/quarto-actions/publish@v2`](https://github.com/quarto-dev/quarto-actions).

---

## 🐞 Troubleshooting

* **Permission denied pushing to gh-pages:** Ensure the calling workflow has `permissions: contents: write` (and `pages: write` if using GitHub Pages deployments).
* **Quarto render errors:** The action delegates rendering entirely to `quarto-dev/quarto-actions/publish`. Consult the [quarto-actions documentation](https://github.com/quarto-dev/quarto-actions) for render-related issues.
