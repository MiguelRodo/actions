#!/usr/bin/env bats

ROOT_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
SCRIPT="$ROOT_DIR/scripts/update-package-versions.sh"
ACTION_FILE="$ROOT_DIR/version-release/action.yml"

@test "version-release writes the release version to a Python-only repository" {
  repo="$BATS_TEST_TMPDIR/python-only"
  mkdir -p "$repo"
  cat > "$repo/pyproject.toml" <<'EOF'
[project]
name = "example"
version = "1.2.3"
EOF

  cd "$repo"
  run bash "$SCRIPT" 1.2.4
  [ "$status" -eq 0 ]
  run grep -Fx 'version = "1.2.4"' pyproject.toml
  [ "$status" -eq 0 ]
  [ ! -e DESCRIPTION ]
}

@test "version-release updates a single-quoted Python version" {
  repo="$BATS_TEST_TMPDIR/python-single-quotes"
  mkdir -p "$repo"
  cat > "$repo/pyproject.toml" <<'EOF'
[project]
name = 'example'
version = '1.2.3'
EOF

  cd "$repo"
  run bash "$SCRIPT" 1.2.4
  [ "$status" -eq 0 ]
  run grep -Fx "version = '1.2.4'" pyproject.toml
  [ "$status" -eq 0 ]
}

@test "version-release changes only the project table version" {
  repo="$BATS_TEST_TMPDIR/python-extra-version"
  mkdir -p "$repo"
  cat > "$repo/pyproject.toml" <<'EOF'
[project]
name = "example"
version = "1.2.3"

[tool.example]
version = "9.9.9"
EOF

  cd "$repo"
  run bash "$SCRIPT" 1.2.4
  [ "$status" -eq 0 ]
  run grep -Fx 'version = "1.2.4"' pyproject.toml
  [ "$status" -eq 0 ]
  run grep -Fx 'version = "9.9.9"' pyproject.toml
  [ "$status" -eq 0 ]
}

@test "version-release updates an R-only repository with the package override" {
  repo="$BATS_TEST_TMPDIR/r-only"
  mkdir -p "$repo"
  cat > "$repo/DESCRIPTION" <<'EOF'
Package: example
Version: 2.4.8
Title: Example package
EOF

  cd "$repo"
  run bash "$SCRIPT" 2.4.9 "" " V3.1.0 "
  [ "$status" -eq 0 ]
  run grep -Fx 'Version: 3.1.0' DESCRIPTION
  [ "$status" -eq 0 ]
  [ ! -e pyproject.toml ]
}

@test "version-release honours package override precedence in a combined repository" {
  repo="$BATS_TEST_TMPDIR/combined"
  mkdir -p "$repo"
  cat > "$repo/pyproject.toml" <<'EOF'
[project]
name = "example"
version = "1.0.0"
EOF
  cat > "$repo/DESCRIPTION" <<'EOF'
Package: example
Version: 1.0.0
Title: Example package
EOF

  cd "$repo"
  run bash "$SCRIPT" 4.0.0 " v4.1.0 " ""
  [ "$status" -eq 0 ]
  run grep -Fx 'version = "4.1.0"' pyproject.toml
  [ "$status" -eq 0 ]
  run grep -Fx 'Version: 4.0.0' DESCRIPTION
  [ "$status" -eq 0 ]
}

@test "version-release writes the release version rather than bumping each file" {
  repo="$BATS_TEST_TMPDIR/diverged"
  mkdir -p "$repo"
  cat > "$repo/pyproject.toml" <<'EOF'
[project]
name = "example"
version = "0.1.0"
EOF
  cat > "$repo/DESCRIPTION" <<'EOF'
Package: example
Version: 0.4.0.9000
Title: Example package
EOF

  cd "$repo"
  run bash "$SCRIPT" 1.2.4
  [ "$status" -eq 0 ]
  run grep -Fx 'version = "1.2.4"' pyproject.toml
  [ "$status" -eq 0 ]
  run grep -Fx 'Version: 1.2.4' DESCRIPTION
  [ "$status" -eq 0 ]
}

@test "version-release accepts a four-part R override and rejects malformed overrides" {
  repo="$BATS_TEST_TMPDIR/overrides"
  mkdir -p "$repo"
  cat > "$repo/pyproject.toml" <<'EOF'
[project]
name = "example"
version = "1.0.0"
EOF
  cat > "$repo/DESCRIPTION" <<'EOF'
Package: example
Version: 1.0.0
EOF

  cd "$repo"
  run bash "$SCRIPT" 1.1.0 "" 1.1.0.9000
  [ "$status" -eq 0 ]
  run grep -Fx 'Version: 1.1.0.9000' DESCRIPTION
  [ "$status" -eq 0 ]

  run bash "$SCRIPT" 1.1.0 "1.1/0" ""
  [ "$status" -eq 1 ]
  [[ "$output" == *"Python version '1.1/0' must be in X.Y.Z form"* ]]

  run bash "$SCRIPT" 1.1.0 "" "1.1.0.9.9"
  [ "$status" -eq 1 ]
  [[ "$output" == *"R version '1.1.0.9.9' must be in X.Y.Z or X.Y.Z.W form"* ]]
}

@test "version-release tag runs check package versions without writing them" {
  repo="$BATS_TEST_TMPDIR/tag-check"
  mkdir -p "$repo"
  cat > "$repo/pyproject.toml" <<'EOF'
[project]
name = "example"
version = "1.2.3"
EOF
  cat > "$repo/DESCRIPTION" <<'EOF'
Package: example
Version: 1.2.3
EOF

  cd "$repo"
  run bash "$SCRIPT" 1.2.3 "" "" true
  [ "$status" -eq 0 ]
  [[ "$output" == *"pyproject.toml version matches 1.2.3"* ]]
  [[ "$output" == *"DESCRIPTION version matches 1.2.3"* ]]

  sed -i 's/^Version: .*/Version: 0.4.0.9000/' DESCRIPTION
  run bash "$SCRIPT" 1.2.3 "" "" true
  [ "$status" -eq 1 ]
  [[ "$output" == *"DESCRIPTION has version '0.4.0.9000' but the release tag needs '1.2.3'"* ]]
  run grep -Fx 'Version: 0.4.0.9000' DESCRIPTION
  [ "$status" -eq 0 ]
}

@test "version-release delegates package edits to the tested helper" {
  run grep -F 'scripts/update-package-versions.sh' "$ACTION_FILE"
  [ "$status" -eq 0 ]
  run grep -F 'FROM_TAG: ${{ steps.get_version.outputs.from_tag }}' "$ACTION_FILE"
  [ "$status" -eq 0 ]

  # Per-file bumping was removed; packages follow the resolved release version.
  run grep -F 'determine-bump-type' "$ACTION_FILE"
  [ "$status" -ne 0 ]
  run grep -F "tr -d '[:space:]'" "$ACTION_FILE"
  [ "$status" -ne 0 ]
}
