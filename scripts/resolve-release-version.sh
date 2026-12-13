#!/bin/bash
set -euo pipefail

RAW_VERSION="${1-}"
RAW_BUMP="${2-}"
FALLBACK_CURRENT="${3-0.0.0}"
ALLOW_TAG_REF="${4-false}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

VERSION_INPUT="$("$SCRIPT_DIR/normalize-action-input.sh" "$RAW_VERSION")"
BUMP_INPUT="$("$SCRIPT_DIR/normalize-action-input.sh" "$RAW_BUMP")"

# A pushed tag is authoritative even if a caller supplies a default bump.
if [[ "$ALLOW_TAG_REF" == true && "${GITHUB_REF_TYPE:-}" == tag && "${GITHUB_EVENT_NAME:-}" != workflow_dispatch ]]; then
  VERSION_INPUT="$("$SCRIPT_DIR/normalize-action-input.sh" "${GITHUB_REF_NAME:-}")"
  BUMP_INPUT=""
fi

if [ -n "$VERSION_INPUT" ] && [ -n "$BUMP_INPUT" ]; then
  echo "Error: cannot set both 'version' and 'bump_type'." >&2
  exit 1
fi

HEAD_TAG="$(git tag --points-at HEAD 2>/dev/null | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -1 || true)"

if [ -n "$BUMP_INPUT" ] && [ -n "$HEAD_TAG" ]; then
  "$SCRIPT_DIR/apply-version-bump.sh" "$BUMP_INPUT" 0.0.0 >/dev/null
  # Re-running a partly failed release must finish that release, not bump again.
  echo "HEAD already carries $HEAD_TAG; reusing it instead of applying '$BUMP_INPUT'." >&2
  VERSION="${HEAD_TAG#v}"
elif [ -n "$BUMP_INPUT" ]; then
  PREV_TAG="$(git tag --sort=version:refname | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | tail -1 || true)"
  CURRENT="${PREV_TAG#v}"
  CURRENT="${CURRENT:-$FALLBACK_CURRENT}"
  if [ -z "$CURRENT" ]; then
    echo "Error: could not determine a current version to bump." >&2
    exit 1
  fi
  VERSION="$("$SCRIPT_DIR/apply-version-bump.sh" "$BUMP_INPUT" "$CURRENT")"
elif [ -n "$VERSION_INPUT" ]; then
  VERSION="${VERSION_INPUT#v}"
else
  echo "Error: could not resolve a release version from version, bump_type, or an allowed tag ref." >&2
  exit 1
fi

if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Error: version '$VERSION' is not valid semver (X.Y.Z)." >&2
  exit 1
fi

printf '%s\n' "$VERSION"
