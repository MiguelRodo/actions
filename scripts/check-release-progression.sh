#!/bin/bash
set -euo pipefail

NEW_VERSION="${1:?Usage: check-release-progression.sh <NEW_VERSION> <VERSION_FORCE>}"
VERSION_FORCE="${2:-false}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

VERSION_FORCE_INPUT="$("$SCRIPT_DIR/normalize-action-input.sh" "$VERSION_FORCE")"
if [ "$VERSION_FORCE_INPUT" != "true" ] && [ "$VERSION_FORCE_INPUT" != "false" ]; then
  echo "Error: version_force must be 'true' or 'false', got: '${VERSION_FORCE}'" >&2
  exit 1
fi

# Strict vX.Y.Z tags other than the one being released.
other_tags() {
  grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | grep -vxF "v${NEW_VERSION}" || true
}

PREV_TAG="$(git tag --sort=version:refname | other_tags | tail -1)"

# A partial checkout can have some older tags but still miss the newest one.
# Do not confuse a failed remote query with an empty release history.
REMOTE_REFS="$(git ls-remote --tags --refs origin)"
REMOTE_TAGS="$(cut -f2 <<<"$REMOTE_REFS" | cut -d/ -f3- | other_tags | LC_ALL=C sort)"
LOCAL_TAGS="$(git tag | other_tags | LC_ALL=C sort)"
if [[ "$(git rev-parse --is-shallow-repository)" == true || "$REMOTE_TAGS" != "$LOCAL_TAGS" ]]; then
  echo "Error: release history is shallow or the local release tags differ from origin." >&2
  echo "  Use actions/checkout with fetch-depth: 0 so every tag is fetched." >&2
  exit 1
fi

if [ "$VERSION_FORCE_INPUT" = "true" ]; then
  echo "version_force is true; skipping version progression check."
  exit 0
fi

if [ -z "$PREV_TAG" ]; then
  echo "No previous semver tag found; skipping version progression check."
  exit 0
fi

"$SCRIPT_DIR/check-version-progression.sh" "$NEW_VERSION" "${PREV_TAG#v}"
