#!/bin/bash
# Usage: update-floating-release-tags.sh [--check] <vX.Y.Z>
#
# Moves vX.Y, vX and latest to TAG only when TAG is the highest strict vX.Y.Z
# tag in that minor line, that major line and overall respectively, so a
# forced backport never moves an alias backwards. With --check, prints
# latest=true or latest=false (whether TAG is the newest release) and changes
# nothing; callers use it for the GitHub Release make_latest setting.
set -euo pipefail

CHECK=false
if [[ "${1:-}" == "--check" ]]; then
  CHECK=true
  shift
fi
TAG="${1:-}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [[ ! "$TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Usage: update-floating-release-tags.sh [--check] <vX.Y.Z>" >&2
  exit 1
fi

# True when TAG sorts highest among strict semver tags matching the glob.
is_highest() {
  local top
  top="$({ git tag -l "$1" | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' || true; echo "$TAG"; } | sort -V | tail -1)"
  [[ "$top" == "$TAG" ]]
}

if [[ "$CHECK" == "true" ]]; then
  if is_highest 'v*'; then echo "latest=true"; else echo "latest=false"; fi
  exit 0
fi

HEAD_SHA="$(git rev-parse HEAD)"
bash "$SCRIPT_DIR/check-release-tag.sh" "$TAG" "$HEAD_SHA"

MAJOR="${TAG%%.*}"
MINOR="${TAG%.*}"
REFS=()
for name in "$MINOR" "$MAJOR" latest; do
  if [[ "$name" == latest ]]; then glob="v*"; else glob="$name.*"; fi
  if is_highest "$glob"; then
    git tag -fa "$name" -m "Update $name to point to $TAG"
    REFS+=("refs/tags/$name")
  else
    echo "Leaving $name unchanged: a newer release than $TAG exists."
  fi
done

if [[ ${#REFS[@]} -gt 0 ]]; then
  git push --atomic --force origin "${REFS[@]}"
fi
