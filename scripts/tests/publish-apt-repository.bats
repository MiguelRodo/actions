#!/usr/bin/env bats

ROOT_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
SCRIPT="$ROOT_DIR/scripts/publish-apt-repository.sh"

setup() {
  export TEST_ROOT="$BATS_TEST_TMPDIR/work"
  export FAKE_BIN="$BATS_TEST_TMPDIR/bin"
  export FAKE_GIT_LOG="$BATS_TEST_TMPDIR/git.log"
  export FAKE_ASKPASS_PATH="$BATS_TEST_TMPDIR/askpass-path"
  export TEST_SNAPSHOT="$BATS_TEST_TMPDIR/published-repository"
  mkdir -p "$TEST_ROOT" "$FAKE_BIN"

  cat > "$FAKE_BIN/dpkg-deb" <<'EOF'
#!/usr/bin/env bash
case "$3" in
  Version) echo 1.2.3 ;;
  Package) printf 'demo\n' ;;
  Architecture) printf 'amd64\n' ;;
  *) exit 1 ;;
esac
EOF

  cat > "$FAKE_BIN/dpkg-scanpackages" <<'EOF'
#!/usr/bin/env bash
file=pool/main/d/demo_1.0.0_amd64.deb
[[ -f "$file" ]] || exit 0
printf 'Package: demo\nVersion: 1.2.3\nArchitecture: amd64\nFilename: %s\nSize: 9\nSHA256: %s\n' "$file" "$(sha256sum "$file" | cut -d' ' -f1)"
EOF

  cat > "$FAKE_BIN/apt-ftparchive" <<'EOF'
#!/usr/bin/env bash
printf 'Suite: stable\nArchitectures: amd64\nComponents: main\n'
EOF

  cat > "$FAKE_BIN/git" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$FAKE_GIT_LOG"
case "$1" in
  clone)
    [ -x "$GIT_ASKPASS" ]
    [ "$(stat -c '%a' "$GIT_ASKPASS")" = "700" ]
    [ "$($GIT_ASKPASS 'Username for https://github.com')" = "x-access-token" ]
    [ "$($GIT_ASKPASS 'Password for https://github.com')" = "apt-token" ]
    printf '%s\n' "$GIT_ASKPASS" > "$FAKE_ASKPASS_PATH"
    destination="${*: -1}"
    mkdir -p "$destination/.git"
    if [[ -n "${SIGNED_METADATA:-}" ]]; then
      mkdir -p "$destination/dists/stable"
      touch "$destination/dists/stable/$SIGNED_METADATA"
    fi
    ;;
  rev-parse) printf '%040d\n' 1 ;;
  config|add|commit)
    ;;
  diff)
    exit 1
    ;;
  push)
    rm -rf "$TEST_SNAPSHOT"
    cp -a . "$TEST_SNAPSHOT"
    ;;
  *)
    echo "Unexpected git invocation: $*" >&2
    exit 1
    ;;
esac
EOF

  chmod +x "$FAKE_BIN"/*
}

run_publisher() {
  run env \
    PATH="$FAKE_BIN:$PATH" \
    APT_REPO_INPUT="${APT_REPO_INPUT:-owner/packages}" \
    APT_REPO_TOKEN="apt-token" \
    GITHUB_TOKEN_INPUT="github-token" \
    APT_SIGNING_KEY="" \
    APT_SIGNING_KEY_PASSPHRASE="" \
    GITHUB_REPOSITORY=org/demo \
    TAG="v1.2.3" \
    GITHUB_SERVER_URL="https://github.com" \
    RUNNER_TEMP="$BATS_TEST_TMPDIR" \
    "$SCRIPT"
}

@test "publisher fails when apt publishing is requested without Debian packages" {
  cd "$TEST_ROOT"

  run_publisher

  [ "$status" -eq 1 ]
  [[ "$output" == *"no .deb files were found in dist/"* ]]
}

@test "publisher rejects an invalid apt repository name" {
  mkdir -p "$TEST_ROOT/dist"
  touch "$TEST_ROOT/dist/demo_1.0.0_amd64.deb"
  cd "$TEST_ROOT"
  APT_REPO_INPUT="invalid-repository"

  run_publisher

  [ "$status" -eq 1 ]
  [[ "$output" == *"apt_repo must be in owner/name format"* ]]
}

@test "publisher builds unsigned multi-architecture metadata and pushes it" {
  mkdir -p "$TEST_ROOT/dist"
  printf 'fake deb\n' > "$TEST_ROOT/dist/demo_1.0.0_amd64.deb"
  cd "$TEST_ROOT"

  run_publisher

  [ "$status" -eq 0 ]
  [ -f "$TEST_SNAPSHOT/pool/main/d/demo_1.0.0_amd64.deb" ]
  [ -f "$TEST_SNAPSHOT/dists/stable/main/binary-amd64/Packages" ]
  [ -f "$TEST_SNAPSHOT/dists/stable/main/binary-amd64/Packages.gz" ]
  [ -f "$TEST_SNAPSHOT/dists/stable/Release" ]
  jq -e '.records[0] | .repository == "org/demo" and .status == "unverified" and .size == 9 and (.source_commit | length == 40)' "$TEST_SNAPSHOT/archive.json"
  [ -s "$TEST_SNAPSHOT/ARCHIVE.md" ]
  grep -F 'add -f -- archive.json ARCHIVE.md pool/main/d/demo_1.0.0_amd64.deb dists/stable' "$FAKE_GIT_LOG"
  [ ! -e "$TEST_SNAPSHOT/dists/stable/InRelease" ]
  grep -q '^commit -m Publish Debian packages for v1.2.3$' "$FAKE_GIT_LOG"
  grep -q '^push origin HEAD:main$' "$FAKE_GIT_LOG"
  grep -q '^clone --branch main --single-branch https://github.com/owner/packages.git ' "$FAKE_GIT_LOG"
  ! grep -q 'apt-token\|github-token' "$FAKE_GIT_LOG"
  [ ! -e "$(dirname "$(cat "$FAKE_ASKPASS_PATH")")" ]
}

@test "shared publisher uses the common temporary askpass helper" {
  run grep -F 'source "$SCRIPT_DIR/git-auth-askpass.sh"' "$SCRIPT"
  [ "$status" -eq 0 ]
  run awk '
    /trap cleanup EXIT/ { trap_line=NR }
    /setup_git_askpass/ { setup_line=NR }
    END { exit (trap_line && setup_line && trap_line < setup_line) ? 0 : 1 }
  ' "$SCRIPT"
  [ "$status" -eq 0 ]
  run grep -F 'cleanup_git_askpass' "$SCRIPT"
  [ "$status" -eq 0 ]
  run grep -F 'ASKPASS_SCRIPT=' "$SCRIPT"
  [ "$status" -ne 0 ]
}

@test "Go and Rust release actions call the shared publisher through environment data" {
  for action in go-version-release/action.yml rust-version-release/action.yml; do
    # These are literal GitHub expression and runner variable references in action YAML.
    # shellcheck disable=SC2016
    run grep -F 'run: "$GITHUB_ACTION_PATH/../scripts/publish-apt-repository.sh"' "$ROOT_DIR/$action"
    [ "$status" -eq 0 ]
    # shellcheck disable=SC2016
    run grep -F 'APT_REPO_INPUT: ${{ inputs.apt_repo }}' "$ROOT_DIR/$action"
    [ "$status" -eq 0 ]
    # shellcheck disable=SC2016
    run grep -F 'APT_SIGNING_KEY: ${{ inputs.apt_signing_key }}' "$ROOT_DIR/$action"
    [ "$status" -eq 0 ]
  done
}

@test "publisher refuses to remove existing signatures without a key" {
  mkdir -p "$TEST_ROOT/dist"
  touch "$TEST_ROOT/dist/demo_1.0.0_amd64.deb"
  cd "$TEST_ROOT"
  for file in InRelease Release.gpg; do
    export SIGNED_METADATA="$file"
    run_publisher
    [ "$status" -ne 0 ]
    [[ "$output" == *"refusing to publish unsigned metadata"* ]]
    ! grep -q '^push ' "$FAKE_GIT_LOG"
  done
}

@test "different bytes for an existing pool path cannot replace a release" {
  cd "$TEST_ROOT"
  mkdir -p dist/{a,b}
  echo first > dist/a/demo_1.2.3_amd64.deb
  echo second > dist/b/demo_1.2.3_amd64.deb
  run_publisher
  [ "$status" -ne 0 ]
  [[ "$output" == *"refusing to replace"* ]]
  ! grep -q '^push ' "$FAKE_GIT_LOG"
}

@test "publisher stops before push if the architecture index omitted a package" {
  cd "$TEST_ROOT"
  mkdir dist
  echo demo >dist/demo-1.2.3.deb
  run_publisher
  [ "$status" -ne 0 ]
  [[ "$output" == *"missing index entry"* ]]
  ! grep -q '^push ' "$FAKE_GIT_LOG"
}
