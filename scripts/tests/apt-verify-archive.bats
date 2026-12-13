#!/usr/bin/env bats

VERIFY="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)/apt-verify-archive.sh"

setup() {
  cd "$BATS_TEST_TMPDIR"
  git init -q
  git config user.name test
  git config user.email test@example.org
  mkdir -p pkg/DEBIAN bin pool/main/d
  cat >pkg/DEBIAN/control <<'CONTROL'
Package: demo
Version: 1:2.3.4-1
Architecture: arm64
Maintainer: Test <test@example.org>
Description: Archive verification fixture
CONTROL
  export DEB=pool/main/d/demo_2.3.4_arm64.deb
  dpkg-deb --build pkg "$DEB"
  mkdir -p dists/stable/main/binary-arm64
  printf 'Package: demo\nVersion: 1:2.3.4-1\nArchitecture: arm64\nFilename: %s\nSize: %s\nSHA256: %s\n' "$DEB" "$(stat -c %s "$DEB")" "$(sha256sum "$DEB" | cut -d' ' -f1)" >dists/stable/main/binary-arm64/Packages
  cp "$DEB" upstream.deb
  git add pool
  git commit -qm package
  echo "$DEB" >plan
  export APT_ARCHIVE_REPOSITORIES=$'another=org/another\ndemo=org/upstream'
  export PATH="$PWD/bin:$PATH"
  cat >bin/gh <<'MOCK'
#!/usr/bin/env bash
case "$*" in
  "api repos/org/upstream/releases/tags/v2.3.4")
    case "${SCENARIO:-}" in
      missing) exit 1 ;;
      invalid) echo 'invalid json' ;;
      draft) echo '{"tag_name":"v2.3.4","draft":true,"assets":[{"name":"demo_2.3.4_arm64.deb","state":"uploaded","id":42}]}' ;;
      wrong-arch) echo '{"tag_name":"v2.3.4","draft":false,"assets":[{"name":"demo_2.3.4_amd64.deb","state":"uploaded","id":42}]}' ;;
      *) echo '{"tag_name":"v2.3.4","draft":false,"assets":[{"name":"demo_2.3.4_arm64.deb","state":"uploaded","id":42}]}' ;;
    esac ;;
  "api -H Accept: application/octet-stream repos/org/upstream/releases/assets/42")
    cat upstream.deb
    if [[ "${SCENARIO:-}" = interrupted ]]; then exit 1; fi ;;
  *) exit 1 ;;
esac
MOCK
  chmod +x bin/gh
}

@test "published release with exact asset and matching bytes permits pruning" {
  run "$VERIFY" plan
  [ "$status" -eq 0 ]
  [[ "$output" == *"Verified $DEB"* ]]
}

@test "an unverified asset always stops pruning" {
  for scenario in missing invalid draft wrong-arch interrupted; do
    run env SCENARIO="$scenario" "$VERIFY" plan
    [ "$status" -ne 0 ]
    [[ "$output" == *"retaining $DEB"* ]]
  done
  echo changed >upstream.deb
  run "$VERIFY" plan
  [ "$status" -ne 0 ]
  [[ "$output" == *"SHA-256 mismatch"* ]]
}

@test "unknown and ambiguous mappings cannot authorize a deletion" {
  for mapping in '' invalid other=org/upstream $'demo=org/upstream\ndemo=org/other'; do
    run env APT_ARCHIVE_REPOSITORIES="$mapping" "$VERIFY" plan
    [ "$status" -ne 0 ]
  done
}

@test "even an archived current file cannot erase different historical bytes" {
  echo different >"$DEB"
  git commit -qam changed
  cp upstream.deb "$DEB"
  git commit -qam restored
  run "$VERIFY" plan
  [ "$status" -ne 0 ]
  [[ "$output" == *"different historical contents"* ]]
}

@test "an empty plan still validates the map without calling GitHub" {
  : > plan
  echo 'exit 1' > bin/gh
  run "$VERIFY" plan
  [ "$status" -eq 0 ]
  for mapping in '' invalid; do
    run env APT_ARCHIVE_REPOSITORIES="$mapping" "$VERIFY" plan
    [ "$status" -ne 0 ]
  done
}

@test "the ledger survives simulated cleanup and verifies a restored asset" {
  "$VERIFY" plan
  cp archive.json original
  "$VERIFY" plan
  cmp original archive.json
  rm "$DEB"
  jq -e '.records | length == 1 and .[0].status == "verified" and
    .[0].version == "1:2.3.4-1" and .[0].architecture == "arm64" and
    .[0].asset_url == "https://github.com/org/upstream/releases/download/v2.3.4/demo_2.3.4_arm64.deb"' archive.json
  grep -Fq "$(jq -r '.records[0].sha256' archive.json)" ARCHIVE.md
  gh api -H 'Accept: application/octet-stream' repos/org/upstream/releases/assets/42 > restored.deb
  printf '%s  restored.deb\n' "$(jq -r '.records[0].sha256' archive.json)" | sha256sum -c -
}

@test "unreadable packages and corrupt archives identify the failing path and stop pruning" {
  echo invalid >archive.json
  run "$VERIFY" plan
  [ "$status" -ne 0 ]
  [[ "$output" == *"retaining $DEB"* ]]
  [ "$(cat archive.json)" = invalid ]
  echo invalid >"$DEB"
  run "$VERIFY" plan
  [ "$status" -ne 0 ]
  [[ "$output" == *"retaining $DEB"* ]]
}

@test "publication evidence survives verification and retries cannot downgrade it" {
  local commit
  commit=$(git rev-parse HEAD)
  local record=(python3 "$(dirname "$VERIFY")/record-apt-package.py" . "$DEB" demo 1:2.3.4-1 arm64 org/upstream v2.3.4 unverified "$commit")
  "${record[@]}"
  "$VERIFY" plan
  "${record[@]}"
  jq -e --arg commit "$commit" '(.records | map(.status)) == ["unverified","verified"] and
    .records[1].source_commit == $commit' archive.json
  echo changed >"$DEB"
  run "${record[@]}"
  [ "$status" -ne 0 ]
  [[ "$output" == *"Conflicting APT publication"* ]]
}

@test "a reused filename cannot conceal different bytes from an earlier revision" {
  "$VERIFY" plan
  jq '.records[0].version = "1:2.3.4-2" | .records[0].sha256 = ("0"*64)' archive.json >old
  mv old archive.json
  run "$VERIFY" plan
  [ "$status" -ne 0 ]
  [[ "$output" == *"Conflicting APT publication for filename"* ]]
}
