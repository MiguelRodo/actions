#!/usr/bin/env bats

ROOT_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
ENSURE_TAG="$ROOT_DIR/scripts/ensure-release-tag.sh"
PROMOTE_TAGS="$ROOT_DIR/scripts/update-floating-release-tags.sh"

setup() {
  REMOTE_DIR="$BATS_TEST_TMPDIR/remote.git"
  WORK_DIR="$BATS_TEST_TMPDIR/work"

  git init --quiet --bare "$REMOTE_DIR"
  git clone --quiet "$REMOTE_DIR" "$WORK_DIR"
  cd "$WORK_DIR" || return 1
  git config user.name "Test User"
  git config user.email "test@example.com"

  echo base > file.txt
  git add file.txt
  git commit --quiet -m "Base"
  OLD_SHA="$(git rev-parse HEAD)"

  git tag -a v1.0.0 -m v1.0.0
  git tag -a v1.0 -m v1.0
  git tag -a v1 -m v1
  git tag -a latest -m latest
  git push --quiet origin HEAD:main v1.0.0 v1.0 v1 latest

  echo next >> file.txt
  git commit --quiet -am "Next"
  NEW_SHA="$(git rev-parse HEAD)"
}

remote_tag_commit() {
  git ls-remote origin "refs/tags/$1^{}" | awk '{print $1}'
}

@test "late release failure leaves floating aliases on the previous release" {
  run bash "$ENSURE_TAG" v1.1.0
  [ "$status" -eq 0 ]

  [ "$(remote_tag_commit v1.1.0)" = "$NEW_SHA" ]
  [ "$(remote_tag_commit v1)" = "$OLD_SHA" ]
  [ "$(remote_tag_commit v1.0)" = "$OLD_SHA" ]
  [ "$(remote_tag_commit latest)" = "$OLD_SHA" ]

  run bash "$PROMOTE_TAGS" v1.1.0
  [ "$status" -eq 0 ]
  [ "$(remote_tag_commit v1)" = "$NEW_SHA" ]
  [ "$(remote_tag_commit v1.1)" = "$NEW_SHA" ]
  [ "$(remote_tag_commit latest)" = "$NEW_SHA" ]
  [ "$(remote_tag_commit v1.0)" = "$OLD_SHA" ]
}

@test "existing specific tag pointing elsewhere is rejected" {
  git tag -a v1.2.0 -m v1.2.0 "$OLD_SHA"
  git push --quiet origin v1.2.0
  git tag -d v1.2.0 >/dev/null

  run bash "$ENSURE_TAG" v1.2.0
  [ "$status" -eq 1 ]
  [[ "$output" == *"not the validated release commit"* ]]
}

@test "all reusable release actions promote floating tags after publication" {
  go="$ROOT_DIR/go-version-release/action.yml"
  rust="$ROOT_DIR/rust-version-release/action.yml"
  r="$ROOT_DIR/r-version-release/action.yml"
  generic="$ROOT_DIR/version-release/action.yml"

  [ "$(grep -n 'Publish Debian packages to apt repository' "$go" | tail -1 | cut -d: -f1)" -lt "$(grep -n 'Update floating major, minor and latest tags' "$go" | cut -d: -f1)" ]
  [ "$(grep -n 'Publish Debian packages to apt repository' "$rust" | tail -1 | cut -d: -f1)" -lt "$(grep -n 'Update floating major, minor and latest tags' "$rust" | cut -d: -f1)" ]
  [ "$(grep -n 'Create GitHub Release' "$r" | tail -1 | cut -d: -f1)" -lt "$(grep -n 'Update floating major, minor and latest tags' "$r" | cut -d: -f1)" ]
  [ "$(grep -n 'Create GitHub Release' "$generic" | tail -1 | cut -d: -f1)" -lt "$(grep -n 'Update floating major, minor and latest tags' "$generic" | cut -d: -f1)" ]
}

@test "a backport moves only the aliases it is newest for" {
  git tag -a v2.0.0 -m v2.0.0 "$OLD_SHA"
  git tag -a v2.0 -m v2.0 "$OLD_SHA"
  git tag -a v2 -m v2 "$OLD_SHA"
  git tag -fa latest -m latest "$OLD_SHA"
  git push --quiet --force origin v2.0.0 v2.0 v2 latest

  run bash "$PROMOTE_TAGS" --check v1.0.1
  [ "$status" -eq 0 ]
  [ "$output" = "latest=false" ]

  git tag -a v1.0.1 -m v1.0.1
  run bash "$PROMOTE_TAGS" v1.0.1
  [ "$status" -eq 0 ]
  [[ "$output" == *"Leaving latest unchanged"* ]]
  [ "$(remote_tag_commit v1.0)" = "$NEW_SHA" ]
  [ "$(remote_tag_commit v1)" = "$NEW_SHA" ]
  [ "$(remote_tag_commit latest)" = "$OLD_SHA" ]
  [ "$(remote_tag_commit v2)" = "$OLD_SHA" ]
}

@test "a release older than its minor and major lines moves no alias" {
  git tag -a v1.1.0 -m v1.1.0 "$OLD_SHA"
  git push --quiet origin v1.1.0

  git tag -a v1.0.1 -m v1.0.1
  run bash "$PROMOTE_TAGS" v1.0.1
  [ "$status" -eq 0 ]
  [ "$(remote_tag_commit v1.0)" = "$NEW_SHA" ]
  [ "$(remote_tag_commit v1)" = "$OLD_SHA" ]
  [ "$(remote_tag_commit latest)" = "$OLD_SHA" ]

  run bash "$PROMOTE_TAGS" --check v1.0.1
  [ "$output" = "latest=false" ]
  run bash "$PROMOTE_TAGS" --check v1.10.0
  [ "$output" = "latest=true" ]
}

@test "release actions mark the GitHub Release latest only for the newest tag" {
  for action in version-release r-version-release rust-version-release; do
    file="$ROOT_DIR/$action/action.yml"
    grep -F 'update-floating-release-tags.sh" --check "$TAG" >> "$GITHUB_OUTPUT"' "$file"
    grep -F 'make_latest: ${{ steps.newest.outputs.latest }}' "$file"
    run grep -F 'make_latest: true' "$file"
    [ "$status" -ne 0 ]
  done
}

@test "a newer release published during a build protects remote aliases" {
  git tag v1.0.2 "$OLD_SHA"
  git push --quiet origin v1.0.2
  git tag -d v1.0.2
  git tag v1.0.1
  run bash "$PROMOTE_TAGS" --check v1.0.1
  [ "$output" = "latest=false" ]
  run bash "$PROMOTE_TAGS" v1.0.1
  [ "$status" -eq 0 ]
  [ "$(remote_tag_commit v1.0)" = "$OLD_SHA" ]
  [ "$(remote_tag_commit latest)" = "$OLD_SHA" ]
}

@test "a conflicting remote tag rejects both the package commit and tag" {
  git branch -M main
  git push --quiet origin HEAD:refs/tags/v1.1.0
  echo 'Package: demo' > DESCRIPTION
  git add DESCRIPTION
  git commit -qm package
  git push --quiet -u origin main
  old=$(git rev-parse HEAD)
  export NEW_VERSION=1.1.0
  for action in version-release r-version-release; do
    echo 'Version: 1.1.0' >> DESCRIPTION
    block=$(awk '/^    - name: Commit version changes/ {found=1}
      found && /^      run: \|/ {body=1; next}
      body && /^    - name:/ {exit}
      body {print}' "$ROOT_DIR/$action/action.yml")
    run bash -e -c "$block"
    [ "$status" -ne 0 ]
    [[ "$output" == *"rejected"* ]]
    [ "$(git -C "$REMOTE_DIR" rev-parse main)" = "$old" ]
    git reset --quiet --hard "$old"
    git tag -d v1.1.0
  done
}
