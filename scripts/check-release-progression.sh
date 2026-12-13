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

# A shallow checkout hides earlier releases, which would skip this guard and
# let floating tags move to an older release. Checked even with version_force.
if [ -z "$PREV_TAG" ]; then
  REMOTE_TAGS="$(git ls-remote --tags --refs origin 2>/dev/null | sed 's|.*refs/tags/||' | other_tags || true)"
  if [ -n "$REMOTE_TAGS" ]; then
    echo "Error: origin has release tags that are not in this checkout." >&2
    echo "  Use actions/checkout with fetch-depth: 0 so every tag is fetched." >&2
    exit 1
  fi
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
