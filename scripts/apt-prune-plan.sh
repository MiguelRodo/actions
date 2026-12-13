#!/usr/bin/env bash
set -euo pipefail

RETENTION="${1:?Usage: apt-prune-plan.sh RETENTION REPO_DIR REPO_LABEL}"
APT_REPO_DIR="${2:?Usage: apt-prune-plan.sh RETENTION REPO_DIR REPO_LABEL}"
REPO_LABEL="${3:?Usage: apt-prune-plan.sh RETENTION REPO_DIR REPO_LABEL}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [[ ! -d "$APT_REPO_DIR/pool/main" ]]; then
  printf "Nothing to prune: pool/main/ not found in '%s' - repository has no packages.\n" "$REPO_LABEL" >&2
  exit 0
fi

if [[ ! -d "$APT_REPO_DIR/dists/stable" ]]; then
  printf "Error: expected dists/stable/ directory not found in '%s'.\n" "$REPO_LABEL" >&2
  printf '  This action is designed for repositories managed by the go-version-release action.\n' >&2
  exit 1
fi

# Only the caller owns the clone and the output file.
exec bash "$SCRIPT_DIR/apt-prune-select-versions.sh" "$RETENTION" "$APT_REPO_DIR"
