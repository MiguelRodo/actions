#!/usr/bin/env bash
# Usage: update-package-versions.sh <RELEASE_VERSION> [PYTHON_VERSION] [R_VERSION] [CHECK_ONLY]
#
# Sets the pyproject.toml and DESCRIPTION versions (when the files exist) to
# the release version, or to the per-package override. With CHECK_ONLY=true
# (tag-triggered runs) nothing is written: the files must already match.
set -euo pipefail

RELEASE_VERSION="${1:?Usage: update-package-versions.sh <RELEASE_VERSION> [PYTHON_VERSION] [R_VERSION] [CHECK_ONLY]}"
PYTHON_VERSION_RAW="${2:-}"
R_VERSION_RAW="${3:-}"
CHECK_ONLY="${4:-false}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

PYTHON_VERSION="$("$SCRIPT_DIR/normalize-action-input.sh" "$PYTHON_VERSION_RAW")"
R_VERSION="$("$SCRIPT_DIR/normalize-action-input.sh" "$R_VERSION_RAW")"
PYTHON_VERSION="${PYTHON_VERSION#v}"
R_VERSION="${R_VERSION#v}"
PYTHON_VERSION="${PYTHON_VERSION:-$RELEASE_VERSION}"
R_VERSION="${R_VERSION:-$RELEASE_VERSION}"

[[ "$PYTHON_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
  echo "Error: Python version '$PYTHON_VERSION' must be in X.Y.Z form." >&2
  exit 1
}
[[ "$R_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || {
  echo "Error: R version '$R_VERSION' must be in X.Y.Z or X.Y.Z.W form." >&2
  exit 1
}

check_version() {
  local file="$1" current="$2" expected="$3"
  if [[ "$current" != "$expected" ]]; then
    echo "Error: $file has version '$current' but the release tag needs '$expected'." >&2
    echo "  Commit the version change before pushing the tag, or run the workflow manually." >&2
    exit 1
  fi
  echo "$file version matches ${expected}."
}

if [[ -f pyproject.toml ]]; then
  CURRENT_PY="$(
    sed -n "/^\[project\][[:space:]]*$/,/^\[/ {
      s/^[[:space:]]*version[[:space:]]*=[[:space:]]*[\"']\([^\"']*\)[\"'].*/\1/p
    }" pyproject.toml | head -n 1 | tr -d '[:space:]'
  )"
  [[ -n "$CURRENT_PY" ]] || {
    echo "Error: could not read version from pyproject.toml" >&2
    exit 1
  }

  if [[ "$CHECK_ONLY" == "true" ]]; then
    check_version pyproject.toml "$CURRENT_PY" "$PYTHON_VERSION"
  else
    sed -i "/^\[project\][[:space:]]*$/,/^\[/ {
      s/^\([[:space:]]*version[[:space:]]*=[[:space:]]*\)\"[^\"]*\"/\1\"${PYTHON_VERSION}\"/
      s/^\([[:space:]]*version[[:space:]]*=[[:space:]]*\)'[^']*'/\1'${PYTHON_VERSION}'/
    }" pyproject.toml
    echo "Python version → ${PYTHON_VERSION}"
  fi
else
  echo "No pyproject.toml found; skipping Python version update."
fi

if [[ -f DESCRIPTION ]]; then
  CURRENT_R="$(sed -n 's/^Version:[[:space:]]*\([0-9][0-9.-]*\).*/\1/p' DESCRIPTION | head -n 1 | tr -d '[:space:]')"
  [[ -n "$CURRENT_R" ]] || {
    echo "Error: could not read Version from DESCRIPTION" >&2
    exit 1
  }

  if [[ "$CHECK_ONLY" == "true" ]]; then
    check_version DESCRIPTION "$CURRENT_R" "$R_VERSION"
  else
    sed -i "s/^Version:.*/Version: ${R_VERSION}/" DESCRIPTION
    echo "R version → ${R_VERSION}"
  fi
else
  echo "No DESCRIPTION found; skipping R version update."
fi
