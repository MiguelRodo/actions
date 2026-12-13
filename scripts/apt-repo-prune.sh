#!/usr/bin/env bash

set -euo pipefail

: "${RETENTION_RAW:?RETENTION_RAW must be set}"
: "${APT_ARCHIVE_REPOSITORIES:?archive_repositories must be set}"
: "${PUSH_TOKEN:?PUSH_TOKEN must be set}"
: "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY must be set}"
: "${GITHUB_SERVER_URL:?GITHUB_SERVER_URL must be set}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/git-auth-askpass.sh
source "$SCRIPT_DIR/git-auth-askpass.sh"
# shellcheck source=scripts/apt-repository-metadata.sh
source "$SCRIPT_DIR/apt-repository-metadata.sh"

RETENTION="${RETENTION_RAW,,}"
DEFAULT_BRANCH="${DEFAULT_BRANCH_INPUT:-${GITHUB_REF_NAME:-}}"
if [[ -z "$DEFAULT_BRANCH" ]]; then
  echo "Error: could not determine the repository default branch." >&2
  exit 1
fi

APT_REPO_DIR=""
PATHS_TO_REMOVE_FILE=""
cleanup() {
  [[ -n "$APT_REPO_DIR" ]] && rm -rf "$APT_REPO_DIR"
  [[ -n "$PATHS_TO_REMOVE_FILE" ]] && rm -f "$PATHS_TO_REMOVE_FILE"
  cleanup_git_askpass
  apt_repository_cleanup_signing
}
trap cleanup EXIT

apt_repository_require_tools

export GIT_TOKEN_FOR_ASKPASS="$PUSH_TOKEN"
setup_git_askpass

REMOTE_URL="${GITHUB_SERVER_URL}/${GITHUB_REPOSITORY}.git"
APT_REPO_DIR="$(mktemp -d "${RUNNER_TEMP:-/tmp}/apt-repo-prune-XXXXXX")"
git clone \
  --branch "$DEFAULT_BRANCH" \
  --single-branch \
  "$REMOTE_URL" \
  "$APT_REPO_DIR"
# Lease the push on the commit we cloned so a concurrent publish fails the push.
CLONED_SHA="$(git -C "$APT_REPO_DIR" rev-parse HEAD)"

PATHS_TO_REMOVE_FILE="$(mktemp "${RUNNER_TEMP:-/tmp}/apt-prune-paths-XXXXXX")"
"$SCRIPT_DIR/apt-prune-plan.sh" "$RETENTION" "$APT_REPO_DIR" "$GITHUB_REPOSITORY" > "$PATHS_TO_REMOVE_FILE"

# Validate the mappings on every run, even when the plan is empty.
(
  cd "$APT_REPO_DIR"
  "$SCRIPT_DIR/apt-verify-archive.sh" "$PATHS_TO_REMOVE_FILE"
)
if [[ ! -s "$PATHS_TO_REMOVE_FILE" ]]; then
  echo "No history rewrite or push required."
  exit 0
fi

# Validate/import the signing key before rewriting history so a signing problem
# cannot leave us with a rewritten repository that cannot be published safely.
apt_repository_setup_signing
apt_repository_check_signing "$APT_REPO_DIR"

(
  cd "$APT_REPO_DIR"
  ROOT_COMMIT="$(git rev-list --max-parents=0 HEAD)"
  if git ls-tree -r --name-only "$ROOT_COMMIT" | grep -qFx -f "$PATHS_TO_REMOVE_FILE"; then
    echo "Warning: one or more files to be pruned exist in the root commit." >&2
    echo "  The root commit SHA will change after the history rewrite." >&2
  fi
)

(
  cd "$APT_REPO_DIR"
  git config user.name "github-actions[bot]"
  git config user.email "41898282+github-actions[bot]@users.noreply.github.com"

  if ! command -v git-filter-repo >/dev/null 2>&1; then
    pip install git-filter-repo --quiet
  fi

  # filter-repo resets the working tree. Persist the verified ledger in the
  # private clone first. Only the final leased push changes the distribution.
  git add -f -- archive.json ARCHIVE.md
  if ! git diff --cached --quiet; then
    git commit -m "Record verified Debian release assets before pruning"
  fi

  git filter-repo \
    --invert-paths \
    --paths-from-file "$PATHS_TO_REMOVE_FILE" \
    --force

  if git remote get-url origin >/dev/null 2>&1; then
    git remote set-url origin "$REMOTE_URL"
  else
    git remote add origin "$REMOTE_URL"
  fi
)

REPO_OWNER="${GITHUB_REPOSITORY%%/*}"
REPO_NAME="${GITHUB_REPOSITORY##*/}"
apt_repository_regenerate_metadata "$APT_REPO_DIR" "$REPO_OWNER" "$REPO_NAME" clear

(
  cd "$APT_REPO_DIR"
  git add -A

  if git diff --cached --quiet; then
    echo "No apt metadata changes required after pruning."
  else
    git commit -m "Prune apt repository: apply '${RETENTION}' retention policy"
  fi

  git push --force-with-lease="refs/heads/${DEFAULT_BRANCH}:${CLONED_SHA}" origin "HEAD:${DEFAULT_BRANCH}"
)
