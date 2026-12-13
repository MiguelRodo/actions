#!/usr/bin/env bats

ROOT_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
ACTION_FILE="$ROOT_DIR/rust-version-release/action.yml"
SCRIPT="$ROOT_DIR/scripts/update-cargo-version.sh"

# Print the run block of the named action step.
step_script() {
  awk -v name="$1" '
    $0 == "    - name: " name { in_step = 1; next }
    in_step && /^    - name:/ { exit }
    in_step && in_run { sub(/^        /, ""); print; next }
    in_step && /^      run: \|$/ { in_run = 1 }
  ' "$ACTION_FILE"
}

# Create a git repo with a remote, a Cargo package at 1.2.3 and a fake cargo.
setup_cargo_repo() {
  work_dir="$BATS_TEST_TMPDIR/repo"
  fake_bin="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$fake_bin"
  git init -q --bare "$BATS_TEST_TMPDIR/remote.git"
  git init -q -b main "$work_dir"
  cd "$work_dir"
  git config user.name test
  git config user.email test@example.com
  printf '[package]\nname = "example"\nversion = "1.2.3"\n' > Cargo.toml
  printf '[[package]]\nname = "example"\nversion = "1.2.3"\n' > Cargo.lock
  git add Cargo.toml Cargo.lock
  git commit -qm init
  git remote add origin "$BATS_TEST_TMPDIR/remote.git"
  git push -q -u origin main

  # Fake `cargo update --workspace`: copy the package version into Cargo.lock.
  cat > "$fake_bin/cargo" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$CARGO_LOG"
if [ "$*" = "update --workspace" ]; then
  version="$(sed -n 's/^version = "\(.*\)"$/\1/p' Cargo.toml)"
  sed -i "s/^version = .*/version = \"$version\"/" Cargo.lock
fi
SH
  chmod +x "$fake_bin/cargo"
  export PATH="$fake_bin:$PATH" CARGO_LOG="$BATS_TEST_TMPDIR/cargo.log"
  export GITHUB_ACTION_PATH="$ROOT_DIR/rust-version-release"
}

@test "rust-version-release action exists and is a composite action" {
  run cat "$ACTION_FILE"
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" =~ "Rust Version and Release" ]]
  [[ "$output" =~ "using: \"composite\"" ]]
}

@test "rust-version-release inputs include github_token, apt inputs, and rust_version defaults" {
  run grep "github_token:" "$ACTION_FILE"
  [ "$status" -eq 0 ]
  run grep "apt_repo:" "$ACTION_FILE"
  [ "$status" -eq 0 ]
  run grep -A 3 "rust_version:" "$ACTION_FILE"
  [ "$status" -eq 0 ]
  [[ "$output" =~ default:\ \"stable\" ]]
}

@test "rust-version-release updates only the Cargo package version" {
  cargo_toml="$BATS_TEST_TMPDIR/Cargo.toml"
  cat > "$cargo_toml" <<'TOML'
[package]
name = "example"
version = "1.2.3"
edition = "2021"

[dependencies.serde]
version = "1.0.0"
features = ["derive"]
TOML

  run bash "$SCRIPT" 2.0.1 "$cargo_toml"
  [ "$status" -eq 0 ]

  run grep -Fx 'version = "2.0.1"' "$cargo_toml"
  [ "$status" -eq 0 ]
  run grep -Fx 'version = "1.0.0"' "$cargo_toml"
  [ "$status" -eq 0 ]
}

@test "rust-version-release rejects an invalid Cargo version without changing the file" {
  cargo_toml="$BATS_TEST_TMPDIR/Cargo.toml"
  printf '[package]\nname = "example"\nversion = "1.2.3"\n' > "$cargo_toml"
  before="$(cat "$cargo_toml")"

  run bash "$SCRIPT" '2.0.1; touch nope' "$cargo_toml"
  [ "$status" -ne 0 ]
  [[ "$output" == *"not valid semver"* ]]
  [ "$(cat "$cargo_toml")" = "$before" ]
  [ ! -e "$BATS_TEST_TMPDIR/nope" ]
}

@test "rust-version-release action delegates Cargo mutation to the tested helper" {
  run grep -F 'bash "$GITHUB_ACTION_PATH/../scripts/update-cargo-version.sh" "$NEW_VERSION" Cargo.toml' "$ACTION_FILE"
  [ "$status" -eq 0 ]

  run grep -F 'sed -i "s/^version =' "$ACTION_FILE"
  [ "$status" -ne 0 ]
}

@test "rust-version-release action sets up Rust" {
  run grep "Setup Rust" "$ACTION_FILE"
  [ "$status" -eq 0 ]
  run grep "uses: dtolnay/rust-toolchain@" "$ACTION_FILE"
  [ "$status" -eq 0 ]
}

@test "rust-version-release builds Debian packages into the release handoff directory" {
  work_dir="$BATS_TEST_TMPDIR/rust-build"
  fake_bin="$work_dir/bin"
  mkdir -p "$fake_bin"

  cat > "$fake_bin/cargo" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$CARGO_LOG"
if [ "${1:-}" = "deb" ]; then
  mkdir -p dist
  printf 'fake deb\n' > dist/example_1.2.3_amd64.deb
fi
SH
  chmod +x "$fake_bin/cargo"

  build_commands="$(
    sed -n '
      /- name: Build Debian packages/,/- name: Create or verify base tag/ {
        /^[[:space:]]*cargo / {
          s/^[[:space:]]*//
          p
        }
      }
    ' "$ACTION_FILE"
  )"
  [ -n "$build_commands" ]

  run bash -c "cd \"$work_dir\" && PATH=\"$fake_bin:\$PATH\" CARGO_LOG=\"$work_dir/cargo.log\" CARGO_DEB_VERSION=3.8.0 bash -c '$build_commands'"
  [ "$status" -eq 0 ]

  run cat "$work_dir/cargo.log"
  [ "$status" -eq 0 ]
  [ "$output" = $'install cargo-deb --version 3.8.0 --locked\ndeb --output dist/' ]
  [ -f "$work_dir/dist/example_1.2.3_amd64.deb" ]

  run grep -F 'files: dist/*' "$ACTION_FILE"
  [ "$status" -eq 0 ]
  run grep -F "find dist -type f -name '*.deb'" "$ROOT_DIR/scripts/publish-apt-repository.sh"
  [ "$status" -eq 0 ]
}

@test "rust-version-release action publishes GitHub Release" {
  run grep "Publish GitHub Release" "$ACTION_FILE"
  [ "$status" -eq 0 ]
  run grep "uses: softprops/action-gh-release@" "$ACTION_FILE"
  [ "$status" -eq 0 ]
  run grep "files: dist/\\*" "$ACTION_FILE"
  [ "$status" -eq 0 ]
}

@test "rust-version-release pins cargo-deb through an input" {
  run grep -A 3 "cargo_deb_version:" "$ACTION_FILE"
  [ "$status" -eq 0 ]
  [[ "$output" =~ default:\ \"3.8.0\" ]]
  run grep -F 'CARGO_DEB_VERSION: ${{ inputs.cargo_deb_version }}' "$ACTION_FILE"
  [ "$status" -eq 0 ]
}

@test "rust-version-release builds before committing, pushing and tagging" {
  setup_line="$(grep -n 'name: Setup Rust' "$ACTION_FILE" | cut -d: -f1)"
  update_line="$(grep -n 'name: Update Cargo version' "$ACTION_FILE" | cut -d: -f1)"
  build_line="$(grep -n 'name: Build Debian packages' "$ACTION_FILE" | cut -d: -f1)"
  commit_line="$(grep -n 'name: Commit and push Cargo version bump' "$ACTION_FILE" | cut -d: -f1)"
  tag_line="$(grep -n 'name: Create or verify base tag' "$ACTION_FILE" | cut -d: -f1)"
  [ "$setup_line" -lt "$update_line" ]
  [ "$update_line" -lt "$build_line" ]
  [ "$build_line" -lt "$commit_line" ]
  [ "$commit_line" -lt "$tag_line" ]

  [[ "$(step_script 'Update Cargo version')" != *"git push"* ]]
  [[ "$(step_script 'Update Cargo version')" != *"git commit"* ]]
}

@test "rust-version-release refreshes Cargo.lock and commits it with Cargo.toml" {
  setup_cargo_repo
  export NEW_VERSION=1.3.0 TAG=v1.3.0 GITHUB_REF_TYPE=branch

  run bash -c "$(step_script 'Update Cargo version')"
  [ "$status" -eq 0 ]
  [ "$(cat "$CARGO_LOG")" = "update --workspace" ]
  [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ]

  run bash -c "$(step_script 'Commit and push Cargo version bump')"
  [ "$status" -eq 0 ]
  [ -z "$(git status --porcelain)" ]
  [ "$(git rev-parse HEAD)" = "$(git -C "$BATS_TEST_TMPDIR/remote.git" rev-parse main)" ]
  [ "$(git log -1 --format=%s)" = "chore: bump version to 1.3.0" ]
  [ "$(git show --name-only --format= HEAD)" = $'Cargo.lock\nCargo.toml' ]
}

@test "rust-version-release commits Cargo.toml alone when Cargo.lock is untracked" {
  setup_cargo_repo
  git rm -q --cached Cargo.lock
  git commit -qm "untrack lock"
  export NEW_VERSION=1.3.0 TAG=v1.3.0 GITHUB_REF_TYPE=branch

  run bash -c "$(step_script 'Update Cargo version') && $(step_script 'Commit and push Cargo version bump')"
  [ "$status" -eq 0 ]
  [ "$(git log -1 --format=%s)" = "chore: bump version to 1.3.0" ]
  [ "$(git show --name-only --format= HEAD)" = "Cargo.toml" ]
}

# Run Cargo itself offline so the tests exercise TOML parsing and lock validation.
setup_tagged_crate() {
  setup_cargo_repo
  export PATH="${PATH#*:}" CARGO_NET_OFFLINE=true GITHUB_REF_TYPE=tag
  unset CARGO_LOG
  mkdir -p src
  echo 'fn main() {}' >src/main.rs
  sed -i "s/^version = .*/version='1.2.3' # package version/" Cargo.toml
  cargo generate-lockfile
  git add Cargo.toml Cargo.lock src/main.rs
  git commit -qm 'prepare crate'
  git checkout -q --detach
}

@test "rust-version-release rejects a different package version on a tag" {
  setup_tagged_crate
  export NEW_VERSION=1.3.0 TAG=v1.3.0
  run bash -e -c "$(step_script 'Update Cargo version')"
  [ "$status" -ne 0 ]
  [[ "$output" == *"v1.3.0 was pushed with Cargo.toml not at version 1.3.0"* ]]
  git diff --exit-code
}

@test "rust-version-release accepts matching tags without reformatting Cargo.toml" {
  setup_tagged_crate
  export NEW_VERSION=1.2.3 TAG=v1.2.3
  run bash -e -c "$(step_script 'Update Cargo version')"
  [ "$status" -eq 0 ]
  git diff --exit-code
}

@test "rust-version-release rejects a stale tagged Cargo.lock without rewriting it" {
  setup_tagged_crate
  export NEW_VERSION=1.2.3 TAG=v1.2.3
  sed -i 's/1\.2\.3/1.2.2/' Cargo.lock
  git commit -qam 'stale lockfile'
  run bash -e -c "$(step_script 'Update Cargo version')"
  [ "$status" -ne 0 ]
  [[ "$output" == *"--locked"* ]]
  git diff --exit-code
}

@test "a conflicting remote tag cannot leave a Rust version bump on the branch" {
  setup_cargo_repo
  export NEW_VERSION=1.3.0 TAG=v1.3.0 GITHUB_REF_TYPE=branch
  old=$(git rev-parse HEAD)
  git push -q origin HEAD:refs/tags/v1.3.0
  run bash -e -c "$(step_script 'Update Cargo version')"
  [ "$status" -eq 0 ]
  run bash -e -c "$(step_script 'Commit and push Cargo version bump')"
  [ "$status" -ne 0 ]
  [ "$(git -C "$BATS_TEST_TMPDIR/remote.git" rev-parse main)" = "$old" ]
  [ "$(git -C "$BATS_TEST_TMPDIR/remote.git" rev-parse refs/tags/v1.3.0)" = "$old" ]
}
