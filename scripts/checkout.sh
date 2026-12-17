#!/usr/bin/env bash
# Check out the commit that triggered the workflow into GITHUB_WORKSPACE.
# Works for SHA-1 and SHA-256 repositories: the object format is taken from
# the length of GITHUB_SHA.
#
# Env:
#   TOKEN            token used to fetch (required)
#   CHECKOUT_DEPTH   shallow (default): fetch only GITHUB_SHA and check it out
#                    detached
#                    full: fetch all branches and tags, then check out
#                    GITHUB_SHA on a branch named GITHUB_REF_NAME
#   GITHUB_SHA, GITHUB_WORKSPACE, GITHUB_SERVER_URL, GITHUB_REPOSITORY and
#   GITHUB_REF_NAME are set by the runner.

set -euo pipefail

: "${TOKEN:?TOKEN must be set}"
depth="${CHECKOUT_DEPTH:-shallow}"
case "$depth" in
  shallow | full) ;;
  *) echo "::error::CHECKOUT_DEPTH must be shallow or full, got '${depth}'"; exit 1 ;;
esac

case ${#GITHUB_SHA} in
  40) fmt=sha1 ;;
  64) fmt=sha256 ;;
  *) echo "::error::GITHUB_SHA has ${#GITHUB_SHA} characters; expected 40 (sha1) or 64 (sha256)"; exit 1 ;;
esac

cd "$GITHUB_WORKSPACE"
[ ! -e .git ] || { echo "::error::$GITHUB_WORKSPACE already has a .git"; exit 1; }
git init --quiet --object-format="$fmt" .
git remote add origin "${GITHUB_SERVER_URL}/${GITHUB_REPOSITORY}"
auth="$(printf 'x-access-token:%s' "$TOKEN" | base64 | tr -d '\n')"
echo "::add-mask::$auth"
git config --local "http.${GITHUB_SERVER_URL}/.extraheader" "AUTHORIZATION: basic $auth"
if [ "$depth" = full ]; then
  git fetch --prune --tags origin '+refs/heads/*:refs/remotes/origin/*' '+refs/tags/*:refs/tags/*'
  git checkout -B "$GITHUB_REF_NAME" "$GITHUB_SHA"
else
  git fetch --depth=1 --no-tags origin "$GITHUB_SHA"
  git checkout --detach "$GITHUB_SHA"
fi
