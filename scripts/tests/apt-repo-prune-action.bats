#!/usr/bin/env bats

ROOT_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
ACTION_FILE="$ROOT_DIR/apt-repo-prune/action.yml"
PRUNE_SCRIPT="$ROOT_DIR/scripts/apt-repo-prune.sh"
SELECT_SCRIPT="$ROOT_DIR/scripts/apt-prune-select-versions.sh"
PLAN_SCRIPT="$ROOT_DIR/scripts/apt-prune-plan.sh"

setup() {
  TEST_ROOT="$(mktemp -d)"
  MOCK_BIN="$TEST_ROOT/bin"
  mkdir -p "$MOCK_BIN"

  cat > "$MOCK_BIN/dpkg-deb" <<'EOF'
#!/usr/bin/env bash
base="$(basename "$2" .deb)"
IFS=_ read -r name version arch <<<"$base"
case "$3" in
  Package) printf '%s\n' "$name" ;;
  Version) printf '%s\n' "$version" ;;
  Architecture) printf '%s\n' "$arch" ;;
esac
EOF

  cat > "$MOCK_BIN/dpkg-scanpackages" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

  cat > "$MOCK_BIN/apt-ftparchive" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

  chmod +x "$MOCK_BIN"/*
  export PATH="$MOCK_BIN:$PATH"
  export RUNNER_TEMP="$TEST_ROOT"
}

teardown() {
  rm -rf "$TEST_ROOT"
}

make_deb() {
  local repo_dir="$1"
  local version="$2"
  mkdir -p "$repo_dir/pool/main/d/demo"
  touch "$repo_dir/pool/main/d/demo/demo_${version}_amd64.deb"
}

@test "apt-repo-prune is a Linux-only composite action with the documented inputs" {
  [ -f "$ACTION_FILE" ]
  grep -Fq 'using: "composite"' "$ACTION_FILE"
  grep -Fq 'apt-repo-prune supports Linux runners only' "$ACTION_FILE"
  ! grep -Fq 'repo:' "$ACTION_FILE"

  awk '
    /^  token:$/ { in_block=1; next }
    in_block && /required: true/ { found=1; exit 0 }
    in_block && /^  [^ ]/ { exit 1 }
    END { exit found ? 0 : 1 }
  ' "$ACTION_FILE"

  awk '
    /^  retention:$/ { in_block=1; next }
    in_block && /default: "latest-per-major"/ { found=1; exit 0 }
    in_block && /^  [^ ]/ { exit 1 }
    END { exit found ? 0 : 1 }
  ' "$ACTION_FILE"

  grep -Fq 'apt_signing_key:' "$ACTION_FILE"
  grep -Fq 'apt_signing_key_passphrase:' "$ACTION_FILE"

  awk '
    /^  keep:$/ { in_block=1; next }
    in_block && /default: ""/ { found=1; exit 0 }
    in_block && /^  [^ ]/ { exit 1 }
    END { exit found ? 0 : 1 }
  ' "$ACTION_FILE"
  # shellcheck disable=SC2016
  grep -Fq 'APT_PRUNE_KEEP: ${{ inputs.keep }}' "$ACTION_FILE"
}

@test "action delegates privileged prune orchestration to the script" {
  # shellcheck disable=SC2016
  grep -Fq 'run: bash "$GITHUB_ACTION_PATH/../scripts/apt-repo-prune.sh"' "$ACTION_FILE"
  ! grep -Fq 'git filter-repo' "$ACTION_FILE"
  ! grep -Fq 'push --force' "$ACTION_FILE"
  ! grep -Fq 'dpkg-scanpackages --multiversion' "$ACTION_FILE"
}

@test "prune script keeps history rewrite and force-push safeguards" {
  bash -n "$PRUNE_SCRIPT"
  grep -Fq 'git filter-repo' "$PRUNE_SCRIPT"
  grep -Fq -- '--invert-paths' "$PRUNE_SCRIPT"
  grep -Fq -- '--paths-from-file "$PATHS_TO_REMOVE_FILE"' "$PRUNE_SCRIPT"
  grep -Fq 'git rev-list --max-parents=0 HEAD' "$PRUNE_SCRIPT"
  grep -Fq 'git push --force-with-lease="refs/heads/${DEFAULT_BRANCH}:${CLONED_SHA}" origin "HEAD:${DEFAULT_BRANCH}"' "$PRUNE_SCRIPT"
  ! grep -Fq 'git push --force origin' "$PRUNE_SCRIPT"
}

@test "prune script uses shared authentication and metadata helpers" {
  grep -Fq 'source "$SCRIPT_DIR/git-auth-askpass.sh"' "$PRUNE_SCRIPT"
  grep -Fq 'source "$SCRIPT_DIR/apt-repository-metadata.sh"' "$PRUNE_SCRIPT"
  grep -Fq 'setup_git_askpass' "$PRUNE_SCRIPT"
  grep -Fq 'cleanup_git_askpass' "$PRUNE_SCRIPT"
  grep -Fq 'apt_repository_setup_signing' "$PRUNE_SCRIPT"
  grep -Fq 'apt_repository_cleanup_signing' "$PRUNE_SCRIPT"
  grep -Fq 'apt_repository_regenerate_metadata' "$PRUNE_SCRIPT"
  ! grep -Fq 'git config --global url.' "$PRUNE_SCRIPT"
  ! grep -E -q 'git remote (add|set-url).*x-access-token' "$PRUNE_SCRIPT"
}

@test "plan treats an empty repository as a successful no-op and preserves the clone" {
  repo_dir="$TEST_ROOT/empty repo"
  mkdir -p "$repo_dir"

  run "$PLAN_SCRIPT" latest "$repo_dir" "octo/apt repo"
  [ "$status" -eq 0 ]
  [[ "$output" == *"repository has no packages"* ]]
  [ -d "$repo_dir" ]
}

@test "plan rejects package pools without dists metadata and preserves the clone" {
  repo_dir="$TEST_ROOT/missing metadata"
  make_deb "$repo_dir" 1.0.0

  run "$PLAN_SCRIPT" latest "$repo_dir" "octo/apt repo"
  [ "$status" -ne 0 ]
  [[ "$output" == *"expected dists/stable"* ]]
  [ -d "$repo_dir" ]
}

@test "plan reports no pruning when retention is already satisfied" {
  repo_dir="$TEST_ROOT/current"
  make_deb "$repo_dir" 1.0.0
  mkdir -p "$repo_dir/dists/stable"

  run "$PLAN_SCRIPT" latest "$repo_dir" "octo/apt"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -d "$repo_dir" ]
}

@test "plan returns exact removal paths when pruning is required" {
  repo_dir="$TEST_ROOT/prune"
  make_deb "$repo_dir" 1.0.0
  make_deb "$repo_dir" 2.0.0
  mkdir -p "$repo_dir/dists/stable"

  run "$PLAN_SCRIPT" latest "$repo_dir" "octo/apt"
  [ "$status" -eq 0 ]
  [ "$output" = "pool/main/d/demo/demo_1.0.0_amd64.deb" ]
  [ -d "$repo_dir" ]
}

@test "orchestrator no-op clones securely, avoids a push, and cleans authentication" {
  export GNUPGHOME="$TEST_ROOT/runner-keys" GPG_PASSPHRASE_FILE="$TEST_ROOT/runner-passphrase"
  mkdir -p "$GNUPGHOME"
  touch "$GNUPGHOME/keep" "$GPG_PASSPHRASE_FILE"
  git_log="$TEST_ROOT/git.log"
  askpass_path_file="$TEST_ROOT/askpass-path"
  export FAKE_GIT_LOG="$git_log"
  export FAKE_ASKPASS_PATH_FILE="$askpass_path_file"

  cat > "$MOCK_BIN/git" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$FAKE_GIT_LOG"
case "$1" in
  clone)
    [ -x "$GIT_ASKPASS" ]
    [ "$($GIT_ASKPASS 'Username for https://github.com')" = "x-access-token" ]
    [ "$($GIT_ASKPASS 'Password for https://github.com')" = "prune-token" ]
    printf '%s\n' "$GIT_ASKPASS" > "$FAKE_ASKPASS_PATH_FILE"
    destination="${*: -1}"
    mkdir -p "$destination/.git" "$destination/pool/main/d/demo" "$destination/dists/stable"
    mkdir -p "$destination/dists/stable/main/binary-amd64"
    printf 'Package: demo\nVersion: 1.0.0\nArchitecture: amd64\nFilename: pool/main/d/demo/demo_1.0.0_amd64.deb\nSize: 0\nSHA256: %s\n' "$(sha256sum </dev/null | cut -d' ' -f1)" >"$destination/dists/stable/main/binary-amd64/Packages"
    touch "$destination/pool/main/d/demo/demo_1.0.0_amd64.deb"
    ;;
  -C)
    [ "$3" = "rev-parse" ] && printf 'cloned-sha\n'
    ;;
  *)
    echo "Unexpected git invocation: $*" >&2
    exit 1
    ;;
esac
EOF
  chmod +x "$MOCK_BIN/git"

  run env \
    PATH="$MOCK_BIN:$PATH" \
    APT_ARCHIVE_REPOSITORIES=demo=owner/tool \
    RETENTION_RAW="LATEST" \
    DEFAULT_BRANCH_INPUT="release" \
    APT_SIGNING_KEY="" \
    APT_SIGNING_KEY_PASSPHRASE="" \
    PUSH_TOKEN="prune-token" \
    GITHUB_REPOSITORY="owner/packages" \
    GITHUB_SERVER_URL="https://github.com" \
    GITHUB_REF_NAME="ignored" \
    RUNNER_TEMP="$TEST_ROOT" \
    bash "$PRUNE_SCRIPT"

  [ "$status" -eq 0 ]
  [[ "$output" == *"No history rewrite or push required."* ]]
  grep -q '^clone --branch release --single-branch https://github.com/owner/packages.git ' "$git_log"
  ! grep -q '^push ' "$git_log"
  [ ! -e "$(dirname "$(cat "$askpass_path_file")")" ]
  [ -f "$GNUPGHOME/keep" ]
  [ -f "$GPG_PASSPHRASE_FILE" ]
}

write_fake_git() {
  cat > "$MOCK_BIN/git" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$FAKE_GIT_LOG"
case "$1" in
  clone)
    destination="${*: -1}"
    mkdir -p "$destination/.git" "$destination/pool/main/d/demo" "$destination/dists/stable"
    mkdir -p "$destination/dists/stable/main/binary-amd64"
    printf 'Package: demo\nVersion: 1.0.0\nArchitecture: amd64\nFilename: pool/main/d/demo/demo_1.0.0_amd64.deb\nSize: 0\nSHA256: %s\n' "$(sha256sum </dev/null | cut -d' ' -f1)" >"$destination/dists/stable/main/binary-amd64/Packages"
    touch "$destination/pool/main/d/demo/demo_1.0.0_amd64.deb"
    touch "$destination/pool/main/d/demo/demo_2.0.0_amd64.deb"
    if [[ "${THREE_VERSIONS:-}" == true ]]; then
      touch "$destination/pool/main/d/demo/demo_3.0.0_amd64.deb"
    fi
    if [ "${FAKE_SIGNED:-}" = "true" ]; then
      touch "$destination/dists/stable/InRelease"
    fi
    ;;
  -C)
    [ "$3" = "rev-parse" ] && printf 'cloned-sha\n'
    ;;
  hash-object) printf 'fake-blob\n' ;;
  ls-tree)
    if [[ "$2" = root-sha ]]; then
      printf '100644 blob fake-blob\t%s\n' "$4"
    fi
    ;;
  rev-list) printf 'root-sha\n' ;;
  diff) exit 1 ;;
  filter-repo)
    grep -Fxq 'commit -m Record verified Debian release assets before pruning' "$FAKE_GIT_LOG"
    jq -e '.records[0].status == "verified"' archive.json
    mv pool/main/d/demo/demo_1.0.0_amd64.deb "$FAKE_GIT_LOG.pruned"
    ;;
  config | remote | add | commit | push) ;;
  *)
    echo "Unexpected git invocation: $*" >&2
    exit 1
    ;;
esac
EOF
  chmod +x "$MOCK_BIN/git"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$MOCK_BIN/git-filter-repo"
  chmod +x "$MOCK_BIN/git-filter-repo"
  export APT_ARCHIVE_REPOSITORIES=demo=owner/tool
  cat > "$MOCK_BIN/gh" <<'EOF'
#!/usr/bin/env bash
case "${*: -1}" in
  repos/owner/tool/releases/tags/v1.0.0)
    echo '{"tag_name":"v1.0.0","draft":false,"assets":[{"name":"demo_1.0.0_amd64.deb","id":42,"state":"uploaded"}]}'
    ;;
  repos/owner/tool/releases/assets/42) printf '%s' "${FAKE_RELEASE_BYTES:-}" ;;
  *) exit 1 ;;
esac
EOF
  chmod +x "$MOCK_BIN/gh"
}

run_prune() {
  run env \
    PATH="$MOCK_BIN:$PATH" \
    RETENTION_RAW="latest" \
    DEFAULT_BRANCH_INPUT="release" \
    APT_SIGNING_KEY="" \
    APT_SIGNING_KEY_PASSPHRASE="" \
    PUSH_TOKEN="prune-token" \
    GITHUB_REPOSITORY="owner/packages" \
    GITHUB_SERVER_URL="https://github.com" \
    RUNNER_TEMP="$TEST_ROOT" \
    bash "$PRUNE_SCRIPT"
}

@test "orchestrator pushes with a lease on the cloned commit" {
  export FAKE_GIT_LOG="$TEST_ROOT/git.log"
  write_fake_git

  run_prune
  [ "$status" -eq 0 ]
  grep -Fxq 'push --force-with-lease=refs/heads/release:cloned-sha origin HEAD:release' "$FAKE_GIT_LOG"
}

@test "orchestrator refuses to strip signatures from a signed repository without a key" {
  export FAKE_GIT_LOG="$TEST_ROOT/git.log"
  export FAKE_SIGNED=true
  write_fake_git

  run_prune
  [ "$status" -ne 0 ]
  [[ "$output" == *"metadata is signed but apt_signing_key is empty"* ]]
  ! grep -q '^filter-repo' "$FAKE_GIT_LOG"
  ! grep -q '^push ' "$FAKE_GIT_LOG"
}

@test "case-insensitive retention is normalised once by the orchestration layer" {
  grep -Fq 'RETENTION="${RETENTION_RAW,,}"' "$PRUNE_SCRIPT"
  ! grep -Fq 'RETENTION="${RETENTION,,}"' "$PLAN_SCRIPT"
}

@test "default branch comes from repository context with ref fallback" {
  # shellcheck disable=SC2016
  grep -Fq 'DEFAULT_BRANCH_INPUT: ${{ github.event.repository.default_branch }}' "$ACTION_FILE"
  grep -Fq 'DEFAULT_BRANCH="${DEFAULT_BRANCH_INPUT:-${GITHUB_REF_NAME:-}}"' "$PRUNE_SCRIPT"
  ! grep -Fq -- '--branch main' "$PRUNE_SCRIPT"
}

@test "apt-prune-select-versions remains directly tested and syntax-valid" {
  [ -f "$SELECT_SCRIPT" ]
  bash -n "$SELECT_SCRIPT"
}

@test "invalid keep input preserves inherited credentials and cleans the temporary plan" {
  export FAKE_GIT_LOG="$TEST_ROOT/git.log" APT_PRUNE_KEEP=invalid
  export GNUPGHOME="$TEST_ROOT/runner-keys"
  mkdir -p "$GNUPGHOME"
  touch "$GNUPGHOME/keep"
  write_fake_git
  run_prune
  [ "$status" -ne 0 ]
  [ -f "$GNUPGHOME/keep" ]
  ! compgen -G "$TEST_ROOT/apt-prune-paths-*"
  ! grep -q '^push ' "$FAKE_GIT_LOG"
}

@test "a mismatched archive prevents any history rewrite or push" {
  export FAKE_GIT_LOG="$TEST_ROOT/git.log" FAKE_RELEASE_BYTES=different
  write_fake_git
  run_prune
  [ "$status" -ne 0 ]
  [[ "$output" == *"SHA-256 mismatch"* ]]
  ! grep -Eq '^(filter-repo|push) ' "$FAKE_GIT_LOG"
}

@test "one verified archive cannot authorize pruning another missing asset" {
  export FAKE_GIT_LOG="$TEST_ROOT/git.log" THREE_VERSIONS=true
  write_fake_git
  run_prune
  [ "$status" -ne 0 ]
  [[ "$output" == *"Verified pool/main/d/demo/demo_1.0.0_amd64.deb"*"retaining pool/main/d/demo/demo_2.0.0_amd64.deb"* ]]
  ! grep -Eq '^(filter-repo|push) ' "$FAKE_GIT_LOG"
}

@test "an upgrade without archive mappings fails before cloning" {
  export FAKE_GIT_LOG="$TEST_ROOT/git.log"
  write_fake_git
  unset APT_ARCHIVE_REPOSITORIES
  run_prune
  [ "$status" -ne 0 ]
  [[ "$output" == *"archive_repositories must be set"* ]]
  [ ! -e "$FAKE_GIT_LOG" ]
}
