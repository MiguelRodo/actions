#!/usr/bin/env bats

SCRIPT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)/check-tag-on-branch.sh"

setup() {
  export MOCK_BIN="$BATS_TEST_TMPDIR/bin" MOCK_CURL_LOG="$BATS_TEST_TMPDIR/curl.log"
  export GITHUB_REPOSITORY=octo/repo GITHUB_API_URL=https://api.example INPUT_GITHUB_TOKEN=token
  mkdir -p "$MOCK_BIN"
}

# Mock the compare API with an HTTP status and response body.
write_curl_mock() {
  export MOCK_CODE="$1" MOCK_BODY="$2"
  cat > "$MOCK_BIN/curl" <<'MOCK'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$MOCK_CURL_LOG"
while [ "$#" -gt 0 ]; do
  if [ "$1" = "-o" ]; then printf '%s' "$MOCK_BODY" > "$2"; shift; fi
  shift
done
printf '%s' "$MOCK_CODE"
MOCK
  chmod +x "$MOCK_BIN/curl"
}

@test "a commit on the branch passes" {
  for result in ahead identical; do
    write_curl_mock 200 "{\"status\":\"$result\"}"
    run env PATH="$MOCK_BIN:$PATH" "$SCRIPT" python abc123
    [ "$status" -eq 0 ]
  done
  grep -qF 'https://api.example/repos/octo/repo/compare/abc123...python' "$MOCK_CURL_LOG"
}

@test "a commit from another branch is refused" {
  for result in behind diverged; do
    write_curl_mock 200 "{\"status\":\"$result\"}"
    run env PATH="$MOCK_BIN:$PATH" "$SCRIPT" main abc123
    [ "$status" -ne 0 ]
    [[ "$output" == *"is not on branch 'main'"* ]]
  done
}

@test "a missing branch is refused" {
  write_curl_mock 404 '{"message":"Not Found"}'
  run env PATH="$MOCK_BIN:$PATH" "$SCRIPT" nosuchbranch abc123
  [ "$status" -ne 0 ]
  [[ "$output" == *"HTTP 404"* ]]
}
