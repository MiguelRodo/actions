#!/usr/bin/env bats

ROOT_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
SCRIPT="$ROOT_DIR/scripts/update-r-description-version.sh"

@test "r-version-release mutates DESCRIPTION and identifies the release tarball" {
  description="$BATS_TEST_TMPDIR/DESCRIPTION"
  cat > "$description" <<'EOF'
Package: example
Title: Example package
Version: 1.2.3
Description: Keep Version: text elsewhere untouched.
EOF
  touch "$BATS_TEST_TMPDIR/example_1.2.3.tar.gz"

  cd "$BATS_TEST_TMPDIR"
  run bash "$SCRIPT" 2.0.1 "$description"
  [ "$status" -eq 0 ]
  [ "$output" = "example_2.0.1.tar.gz" ]

  run grep -Fx 'Version: 2.0.1' "$description"
  [ "$status" -eq 0 ]
  run grep -Fx 'Description: Keep Version: text elsewhere untouched.' "$description"
  [ "$status" -eq 0 ]
}

@test "r-version-release resolves tag pushes and checks DESCRIPTION instead of committing" {
  action="$ROOT_DIR/r-version-release/action.yml"
  run grep -F 'resolve-release-version.sh" "$RAW_VERSION" "$RAW_BUMP" "$CURRENT" "$FROM_TAG"' "$action"
  [ "$status" -eq 0 ]
  run grep -F "but the pushed tag needs" "$action"
  [ "$status" -eq 0 ]
  run grep -F "if: steps.get_version.outputs.from_tag != 'true'" "$action"
  [ "$status" -eq 0 ]
}

@test "r-version-release builds the package before committing the version" {
  action="$ROOT_DIR/r-version-release/action.yml"
  build_line=$(grep -n 'name: Build R Package' "$action" | cut -d: -f1)
  commit_line=$(grep -n 'name: Commit version changes' "$action" | cut -d: -f1)
  [ "$build_line" -lt "$commit_line" ]
}

@test "a tab after Version is accepted and updated" {
  file="$BATS_TEST_TMPDIR/DESCRIPTION"
  printf 'Package: demo\nVersion:\t1.0.0\n' > "$file"
  run bash "$SCRIPT" 1.0.1 "$file"
  [ "$status" -eq 0 ]
  grep -Fxq 'Version: 1.0.1' "$file"
}
