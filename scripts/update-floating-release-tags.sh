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

# Re-read after the build. Use this same snapshot for the push leases.
REMOTE_REFS="$(git ls-remote --tags --refs origin)"
RELEASES="$(sed -nE 's|^.*refs/tags/(v[0-9]+\.[0-9]+\.[0-9]+)$|\1|p' <<<"$REMOTE_REFS")"
is_highest() {
  local top
  top="$(printf '%s\n' "$RELEASES" "$TAG" | awk -v prefix="$1" 'index($0,prefix)==1' | sort -V | tail -1)"
  [[ "$top" == "$TAG" ]]
}

if [[ "$CHECK" == "true" ]]; then
  if is_highest v; then echo "latest=true"; else echo "latest=false"; fi
  exit 0
fi

HEAD_SHA="$(git rev-parse HEAD)"
bash "$SCRIPT_DIR/check-release-tag.sh" "$TAG" "$HEAD_SHA"

MAJOR="${TAG%%.*}"
MINOR="${TAG%.*}"
REFS=()
LEASES=()
for name in "$MINOR" "$MAJOR" latest; do
  if [[ "$name" == latest ]]; then prefix=v; else prefix="$name."; fi
  if is_highest "$prefix"; then
    expected=$(awk -v ref="refs/tags/$name" '$2 == ref {print $1}' <<<"$REMOTE_REFS")
    LEASES+=("--force-with-lease=refs/tags/$name:$expected")
    git tag -fa "$name" -m "Update $name to point to $TAG"
    REFS+=("refs/tags/$name")
  else
    echo "Leaving $name unchanged: a newer release than $TAG exists."
  fi
done

if [[ ${#REFS[@]} -gt 0 ]]; then
  git push --atomic "${LEASES[@]}" origin "${REFS[@]}"
fi
