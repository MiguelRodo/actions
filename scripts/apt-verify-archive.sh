#!/usr/bin/env bash
# Verify the entire removal plan before allowing any rewrite. Run inside the clone.
set -euo pipefail

plan="${1:?Usage: apt-verify-archive.sh PATHS_FILE}"
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
declare -A repositories=()
while IFS= read -r entry; do
  [[ -n "$entry" ]] || continue
  if [[ ! "$entry" =~ ^([a-z0-9][a-z0-9+.-]*)=([a-zA-Z0-9_-]+/[a-zA-Z0-9_.-]+)$ ]]; then
    echo "Error: archive_repositories requires one package=owner/repository per line." >&2
    exit 1
  fi
  package="${BASH_REMATCH[1]}"
  repo="${BASH_REMATCH[2]}"
  if [[ -n "${repositories[$package]:-}" ]]; then
    echo "Error: duplicate archive mapping for $package." >&2
    exit 1
  fi
  repositories["$package"]="$repo"
done <<<"${APT_ARCHIVE_REPOSITORIES:-}"

if [[ ${#repositories[@]} -eq 0 ]]; then
  echo "Error: archive_repositories needs at least one mapping." >&2
  exit 1
fi

fail() {
  echo "Error: retaining $path and cancelling the entire prune: $1" >&2
  exit 1
}

while IFS= read -r path; do
  [[ "$path" =~ ^pool/([a-zA-Z0-9_.+-]+/)*[a-zA-Z0-9_.+:%~-]+\.deb$ && -f "$path" && ! -L "$path" ]] ||
    fail "expected a regular Debian package under pool/"
  package=$(dpkg-deb -f "$path" Package) || fail "could not read Package"
  version=$(dpkg-deb -f "$path" Version) || fail "could not read Version"
  arch=$(dpkg-deb -f "$path" Architecture) || fail "could not read Architecture"
  repo="${repositories[$package]:-}"
  [[ -n "$repo" ]] || fail "no archive_repositories entry for $package"
  [[ "$version" =~ ^([0-9]+:)?([0-9]+\.[0-9]+\.[0-9]+)(-[0-9][0-9A-Za-z.+~]*)?$ ]] ||
    fail "unsupported Debian version $version"
  tag="v${BASH_REMATCH[2]}"

  # filter-repo removes this path in *every* commit, including earlier contents.
  blob=$(git hash-object --no-filters "$path")
  commits=$(git rev-list --full-history HEAD -- "$path")
  [[ -n "$commits" ]] || fail "missing Git history"
  while IFS= read -r commit; do
    entry=$(git ls-tree "$commit" -- "$path")
    [[ -z "$entry" || "$entry" == "100644 blob $blob"$'\t'"$path" || "$entry" == "100755 blob $blob"$'\t'"$path" ]] ||
      fail "different historical contents at $commit"
  done <<<"$commits"

  echo "Checking $package $version ($arch) against $repo release $tag"
  asset_id=$(gh api "repos/$repo/releases/tags/$tag" |
    jq -er --arg tag "$tag" --arg file "${path##*/}" '
      select(.tag_name == $tag and .draft == false)
      | [.assets[] | select(.name == $file and .state == "uploaded")]
      | select(length == 1) | .[0].id | numbers') ||
    fail "no published release with the exact asset, or GitHub lookup failed"
  [[ "$asset_id" =~ ^[0-9]+$ ]] || fail "invalid release asset ID"
  archived=$(gh api -H 'Accept: application/octet-stream' "repos/$repo/releases/assets/$asset_id" |
    sha256sum) || fail "could not download the release asset"
  local_hash=$(sha256sum < "$path")
  [[ "$archived" == "$local_hash" ]] || fail "release asset SHA-256 mismatch"
  python3 "$script_dir/record-apt-package.py" . "$path" "$package" "$version" "$arch" "$repo" "$tag" verified ||
    fail "could not record verified package"
  echo "Verified $path (SHA-256 ${local_hash%% *})"
done < "$plan"
