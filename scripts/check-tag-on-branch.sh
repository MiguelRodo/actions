#!/bin/bash
# Usage: check-tag-on-branch.sh BRANCH COMMIT
#
# A tag build publishes to the image named after BRANCH. Fail unless BRANCH
# exists and contains COMMIT, so a tag on another branch's commit cannot
# publish that commit under BRANCH's image.

set -euo pipefail

BRANCH="${1:?Usage: check-tag-on-branch.sh BRANCH COMMIT}"
COMMIT="${2:?Usage: check-tag-on-branch.sh BRANCH COMMIT}"
REPO="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is not set}"
API="${GITHUB_API_URL:-https://api.github.com}"
TOKEN="${INPUT_GITHUB_TOKEN:-${GITHUB_TOKEN:-}}"

BODY=$(mktemp)
trap 'rm -f "$BODY"' EXIT

CODE=$(curl -sS -o "$BODY" -w '%{http_code}' \
  -H "Authorization: Bearer ${TOKEN}" \
  -H "Accept: application/vnd.github+json" \
  "${API}/repos/${REPO}/compare/${COMMIT}...${BRANCH}?per_page=1" 2>/dev/null) || true
CODE="${CODE:-000}"

if [ "$CODE" != "200" ]; then
  echo "Error: could not compare tagged commit ${COMMIT} with branch '${BRANCH}' (HTTP ${CODE})." >&2
  echo "A tag build publishes to the image named after its branch, so that branch must exist and contain the commit." >&2
  echo "To publish another branch, run the workflow manually with target_branch set." >&2
  exit 1
fi

STATUS=$(jq -r '.status // empty' "$BODY")
case "$STATUS" in
  ahead|identical)
    echo "Tagged commit ${COMMIT} is on branch '${BRANCH}'." >&2
    ;;
  *)
    echo "Error: tagged commit ${COMMIT} is not on branch '${BRANCH}' (compare status: ${STATUS:-unknown})." >&2
    echo "To publish another branch, run the workflow manually with target_branch set." >&2
    exit 1
    ;;
esac
