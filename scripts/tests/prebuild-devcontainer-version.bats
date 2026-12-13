#!/usr/bin/env bats

ROOT_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
SCRIPT="$ROOT_DIR/scripts/prebuild-devcontainer-version.sh"
ACTION_FILE="$ROOT_DIR/prebuild-devcontainer/action.yml"

setup() {
  export MOCK_BIN="$BATS_TEST_TMPDIR/bin"
  export MOCK_SKOPEO_LOG="$BATS_TEST_TMPDIR/skopeo.log"
  export MOCK_CURL_LOG="$BATS_TEST_TMPDIR/curl.log"
  mkdir -p "$MOCK_BIN"
  : > "$MOCK_SKOPEO_LOG"
  : > "$MOCK_CURL_LOG"
}

write_skopeo_mock() {
  cat > "$MOCK_BIN/skopeo" <<'MOCK'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$MOCK_SKOPEO_LOG"
cat "$MOCK_SKOPEO_RESPONSE"
MOCK
  chmod +x "$MOCK_BIN/skopeo"
}

# Mock the GitHub packages API: org status and body, then user status and body.
write_curl_mock() {
  export MOCK_ORG_CODE="$1" MOCK_ORG_BODY="$2" MOCK_USER_CODE="$3" MOCK_USER_BODY="$4"
  cat > "$MOCK_BIN/curl" <<'MOCK'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$MOCK_CURL_LOG"
out=""
while [ "$#" -gt 0 ]; do
  if [ "$1" = "-o" ]; then out="$2"; shift; fi
  last="$1"
  shift
done
if [[ "$last" == *'&page=2' ]]; then
  printf '%s' "$MOCK_PAGE_TWO" > "$out"; printf '%s' "$MOCK_PAGE_TWO_CODE"
elif [[ "$last" == *'/orgs/'* ]]; then
  printf '%s' "$MOCK_ORG_BODY" > "$out"; printf '%s' "$MOCK_ORG_CODE"
else
  printf '%s' "$MOCK_USER_BODY" > "$out"; printf '%s' "$MOCK_USER_CODE"
fi
MOCK
  chmod +x "$MOCK_BIN/curl"
}

@test "non-GHCR bump and cache decisions share one registry read" {
  response="$BATS_TEST_TMPDIR/skopeo.json"
  printf '%s\n' '{"Tags":["latest","v1.2.3","v1.2","v1","other"]}' > "$response"
  export MOCK_SKOPEO_RESPONSE="$response"
  write_skopeo_mock

  run bash -c 'PATH="$1:$PATH" "$2" registry.example/repo "" patch false refs/heads/main 2>"$3"' \
    _ "$MOCK_BIN" "$SCRIPT" "$BATS_TEST_TMPDIR/stderr"
  [ "$status" -eq 0 ]
  run jq -e '.image_tag == "v1.2.4" and .cache_from == "registry.example/repo:latest"' <<<"$output"
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$MOCK_SKOPEO_LOG")" -eq 1 ]
}

@test "version progression uses the snapshot and version_force remains the escape hatch" {
  response="$BATS_TEST_TMPDIR/skopeo.json"
  printf '%s\n' '{"Tags":["v1.2.3"]}' > "$response"
  export MOCK_SKOPEO_RESPONSE="$response"
  write_skopeo_mock

  run bash -c 'PATH="$1:$PATH" "$2" registry.example/repo v1.2.5 "" false refs/heads/main 2>/dev/null' \
    _ "$MOCK_BIN" "$SCRIPT"
  [ "$status" -ne 0 ]

  run bash -c 'PATH="$1:$PATH" "$2" registry.example/repo v1.2.5 "" true refs/heads/main 2>/dev/null' \
    _ "$MOCK_BIN" "$SCRIPT"
  [ "$status" -eq 0 ]
  run jq -e '.image_tag == "v1.2.5" and .cache_from == "registry.example/repo:v1.2.3"' <<<"$output"
  [ "$status" -eq 0 ]
}

@test "GHCR keeps org-to-user fallback without a second decision-time fetch" {
  write_curl_mock 404 '{}' 200 '[{"metadata":{"container":{"tags":["latest","v2.0.0"]}}},{"metadata":{"container":{"tags":["v1.9.9"]}}}]'

  run bash -c 'PATH="$1:$PATH" INPUT_GITHUB_TOKEN=token "$2" ghcr.io/octo/pkg "" patch false refs/heads/main 2>/dev/null' \
    _ "$MOCK_BIN" "$SCRIPT"
  [ "$status" -eq 0 ]
  run jq -e '.image_tag == "v2.0.1" and .cache_from == "ghcr.io/octo/pkg:latest"' <<<"$output"
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$MOCK_CURL_LOG")" -eq 2 ]
  grep -q '/orgs/octo/packages/container/pkg/versions' "$MOCK_CURL_LOG"
  grep -q '/users/octo/packages/container/pkg/versions' "$MOCK_CURL_LOG"
}

@test "git tag trigger remains a version source" {
  response="$BATS_TEST_TMPDIR/skopeo.json"
  printf '%s\n' '{"Tags":[]}' > "$response"
  export MOCK_SKOPEO_RESPONSE="$response"
  write_skopeo_mock

  run bash -c 'PATH="$1:$PATH" "$2" registry.example/repo "" "" false refs/tags/v3.0.0 2>/dev/null' \
    _ "$MOCK_BIN" "$SCRIPT"
  [ "$status" -eq 0 ]
  run jq -e '.image_tag == "v3.0.0"' <<<"$output"
  [ "$status" -eq 0 ]
}

@test "composite action delegates registry and version decisions to one helper" {
  [ "$(grep -c 'scripts/prebuild-devcontainer-version.sh' "$ACTION_FILE")" -eq 1 ]
  ! grep -Eq '(^|[^[:alnum:]_])(curl|skopeo)([^[:alnum:]_]|$)' "$ACTION_FILE"
}

@test "GHCR read failures stop the build instead of restarting at v0.0.0" {
  write_curl_mock 404 '{"message":"Not Found"}' 403 '{"message":"Forbidden"}'

  run bash -c 'PATH="$1:$PATH" INPUT_GITHUB_TOKEN=token "$2" ghcr.io/octo/pkg "" patch false refs/heads/main 2>&1' \
    _ "$MOCK_BIN" "$SCRIPT"
  [ "$status" -ne 0 ]
  [[ "$output" == *"could not read existing versions"* ]]
}

@test "a package that does not exist yet starts from v0.0.0" {
  write_curl_mock 404 '{"message":"Not Found"}' 404 '{"message":"Not Found"}'

  run bash -c 'PATH="$1:$PATH" INPUT_GITHUB_TOKEN=token "$2" ghcr.io/octo/pkg "" minor false refs/heads/main 2>/dev/null' \
    _ "$MOCK_BIN" "$SCRIPT"
  [ "$status" -eq 0 ]
  run jq -e '.image_tag == "v0.1.0" and .alias_tags == "v0.1,v0" and .move_latest == true' <<<"$output"
  [ "$status" -eq 0 ]
}

@test "a new release moves its aliases and latest" {
  response="$BATS_TEST_TMPDIR/skopeo.json"
  printf '%s\n' '{"Tags":["latest","v1.9.0","v1.9","v1"]}' > "$response"
  export MOCK_SKOPEO_RESPONSE="$response"
  write_skopeo_mock

  run bash -c 'PATH="$1:$PATH" "$2" registry.example/repo v1.10.0 "" false refs/heads/main 2>/dev/null' \
    _ "$MOCK_BIN" "$SCRIPT"
  [ "$status" -eq 0 ]
  run jq -e '.alias_tags == "v1.10,v1" and .move_latest == true' <<<"$output"
  [ "$status" -eq 0 ]
}

@test "a forced older release leaves latest and newer aliases alone" {
  response="$BATS_TEST_TMPDIR/skopeo.json"
  printf '%s\n' '{"Tags":["latest","v2.0.0","v1.18.0","v1.17.0"]}' > "$response"
  export MOCK_SKOPEO_RESPONSE="$response"
  write_skopeo_mock

  run bash -c 'PATH="$1:$PATH" "$2" registry.example/repo v1.17.1 "" true refs/heads/main 2>/dev/null' \
    _ "$MOCK_BIN" "$SCRIPT"
  [ "$status" -eq 0 ]
  run jq -e '.alias_tags == "v1.17" and .move_latest == false' <<<"$output"
  [ "$status" -eq 0 ]

  run bash -c 'PATH="$1:$PATH" "$2" registry.example/repo v1.18.1 "" true refs/heads/main 2>/dev/null' \
    _ "$MOCK_BIN" "$SCRIPT"
  [ "$status" -eq 0 ]
  run jq -e '.alias_tags == "v1.18,v1" and .move_latest == false' <<<"$output"
  [ "$status" -eq 0 ]
}

@test "a prerelease tag is pushed without aliases or latest" {
  response="$BATS_TEST_TMPDIR/skopeo.json"
  printf '%s\n' '{"Tags":["latest","v1.0.0"]}' > "$response"
  export MOCK_SKOPEO_RESPONSE="$response"
  write_skopeo_mock

  run bash -c 'PATH="$1:$PATH" "$2" registry.example/repo v2.0.0-rc1 "" true refs/heads/main 2>/dev/null' \
    _ "$MOCK_BIN" "$SCRIPT"
  [ "$status" -eq 0 ]
  run jq -e '.image_tag == "v2.0.0-rc1" and .alias_tags == "" and .move_latest == false' <<<"$output"
  [ "$status" -eq 0 ]
}

@test "later GHCR pages protect aliases and a failed later page aborts publishing" {
  write_curl_mock 200 "$(jq -cn '[range(100) | {metadata:{container:{tags:[]}}}]')" 404 '{}'
  export MOCK_PAGE_TWO_CODE=200 MOCK_PAGE_TWO='[{"metadata":{"container":{"tags":["v1.18.0"]}}}]'
  run env PATH="$MOCK_BIN:$PATH" "$SCRIPT" ghcr.io/octo/pkg v1.17.1 "" true refs/heads/main
  [ "$status" -eq 0 ]
  [[ "$output" == *'"alias_tags": "v1.17"'* ]]
  [[ "$output" == *'"move_latest": false'* ]]
  [ "$(wc -l < "$MOCK_CURL_LOG")" -eq 2 ]

  export MOCK_PAGE_TWO_CODE=404
  run env PATH="$MOCK_BIN:$PATH" "$SCRIPT" ghcr.io/octo/pkg "" patch false refs/heads/main
  [ "$status" -ne 0 ]
}

@test "invalid GHCR histories and HTTP errors cannot fall back to a different package" {
  for body in '' 'broken' '{}' '[{}]' '[{"metadata":{"container":{"tags":"v1"}}}]'; do
    write_curl_mock 200 "$body" 200 '[]'
    run env PATH="$MOCK_BIN:$PATH" "$SCRIPT" ghcr.io/octo/pkg "" patch false refs/heads/main
    [ "$status" -ne 0 ]
  done
  write_curl_mock 503 '{}' 200 '[]'
  run env PATH="$MOCK_BIN:$PATH" "$SCRIPT" ghcr.io/octo/pkg "" patch false refs/heads/main
  [ "$status" -ne 0 ]
}

@test "skopeo errors and invalid responses stop a bump" {
  write_skopeo_mock
  export MOCK_SKOPEO_RESPONSE="$BATS_TEST_TMPDIR/response"
  run env PATH="$MOCK_BIN:$PATH" "$SCRIPT" registry.example/repo "" patch false refs/heads/main
  [ "$status" -ne 0 ]
  echo '{}' >"$MOCK_SKOPEO_RESPONSE"
  run env PATH="$MOCK_BIN:$PATH" "$SCRIPT" registry.example/repo "" patch false refs/heads/main
  [ "$status" -ne 0 ]
}

@test "latest compares full releases across prefixes while aliases stay scoped" {
  write_skopeo_mock
  export MOCK_SKOPEO_RESPONSE="$BATS_TEST_TMPDIR/response"
  for prefix in "" main-; do
    other=main-
    if [ -n "$prefix" ]; then other=""; fi
    printf '{"Tags":["%sv1.18.0"]}' "$other" >"$MOCK_SKOPEO_RESPONSE"
    run bash -c 'PATH="$1:$PATH" "$2" registry.example/repo "$3" "" true refs/heads/main 2>/dev/null' \
      _ "$MOCK_BIN" "$SCRIPT" "${prefix}v1.17.1"
    [ "$status" -eq 0 ]
    jq -e --arg aliases "${prefix}v1.17,${prefix}v1" '.alias_tags == $aliases and .move_latest == false' <<<"$output"
  done
}

@test "execute tag routing through image naming and version resolution" {
  export INPUT_GITHUB_TOKEN=mock GITHUB_ACTION_PATH="$ROOT_DIR/prebuild-devcontainer" GITHUB_REPOSITORY=Octo/Repo GITHUB_SHA=abc123
  export INPUT_TARGET_BRANCH="" INPUT_IMAGE_NAME="" INPUT_REGISTRY=registry.example INPUT_VERSION="" INPUT_BUMP="" INPUT_VERSION_FORCE=false
  export GITHUB_ENV="$BATS_TEST_TMPDIR/env" MOCK_SKOPEO_RESPONSE="$BATS_TEST_TMPDIR/response"
  echo '{"Tags":[]}' >"$MOCK_SKOPEO_RESPONSE"
  write_skopeo_mock
  write_curl_mock 200 '{"status":"ahead"}' 200 '{"status":"ahead"}'
  # Execute the composite's actual Bash blocks, loading GITHUB_ENV between steps.
  for branch in python main; do
    export GITHUB_REF=refs/tags/python-v1.0.0
    if [ "$branch" = main ]; then export GITHUB_REF=refs/tags/v1.0.0; fi
    : >"$GITHUB_ENV"
    for step in "Set branch name" "Set dynamic image name" "Resolve version and cache source"; do
      block=$(awk -v step="$step" '$0 == "    - name: " step {found=1}
        found && /^      run: \|/ {body=1; next}
        body && /^    - name:/ {exit}
        body {print}' "$ACTION_FILE")
      run env PATH="$MOCK_BIN:$PATH" bash -ec 'set -a; source "$GITHUB_ENV"; bash -e -c "$1"' _ "$block"
      [ "$status" -eq 0 ]
    done
    grep -Fx "IMAGE_NAME=registry.example/octo/repo-$branch" "$GITHUB_ENV"
    grep -Fx 'IMAGE_TAG=v1.0.0' "$GITHUB_ENV"
    grep -qF "compare/abc123...$branch?" "$MOCK_CURL_LOG"
  done
}

@test "an unknown repository allows the initial non-GHCR bump" {
  cat > "$MOCK_BIN/skopeo" <<'MOCK'
#!/usr/bin/env bash
echo "name unknown: repository name not known to registry" >&2
exit 1
MOCK
  chmod +x "$MOCK_BIN/skopeo"
  run env PATH="$MOCK_BIN:$PATH" "$SCRIPT" registry.example/repo "" patch false refs/heads/main
  [ "$status" -eq 0 ]
  [[ "$output" == *'"image_tag": "v0.0.1"'* ]]
}

@test "short tags cannot replace floating aliases directly" {
  write_skopeo_mock
  export MOCK_SKOPEO_RESPONSE="$BATS_TEST_TMPDIR/response"
  echo '{"Tags":["v1.18.0"]}' >"$MOCK_SKOPEO_RESPONSE"
  for tag in v1 v1.18 python-v1 latest; do
    run env PATH="$MOCK_BIN:$PATH" "$SCRIPT" registry.example/repo "" "" true "refs/tags/$tag"
    [ "$status" -ne 0 ]
    [[ "$output" == *"floating alias"* ]]
  done
}

@test "a dot in a release prefix matches only a literal dot" {
  write_skopeo_mock
  export MOCK_SKOPEO_RESPONSE="$BATS_TEST_TMPDIR/response"
  echo '{"Tags":["py310-v1.2.3","py.10-v1.0.0"]}' >"$MOCK_SKOPEO_RESPONSE"
  run env PATH="$MOCK_BIN:$PATH" "$SCRIPT" registry.example/repo py.10-v1.0.1 "" false refs/heads/main
  [ "$status" -eq 0 ]
  [[ "$output" == *'"alias_tags": "py.10-v1.0,py.10-v1"'* ]]
  [[ "$output" == *'"move_latest": false'* ]]
  [[ "$output" == *'"cache_from": "registry.example/repo:py.10-v1.0.0"'* ]]
}
