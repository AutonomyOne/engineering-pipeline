#!/usr/bin/env bash
# Repository hygiene: pinned actions, no internal names, secrets, exact versions.

set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"

cd "$ROOT" || exit 1

workflow_files="$(find .github/workflows -name '*.yml' | sort)"
action_files="$(find actions -name 'action.yml' | sort)"
all_yaml="$workflow_files
$action_files"

# --- Third-party actions are pinned to a full commit SHA with a version -----
unpinned=""
checkout_users=""
while IFS= read -r file; do
  [ -n "$file" ] || continue
  while IFS= read -r line; do
    ref="$(printf '%s' "$line" | sed -E 's/^[[:space:]]*(-[[:space:]]*)?uses:[[:space:]]*//')"
    case "$ref" in ./*) continue ;; esac
    if ! printf '%s' "$ref" | grep -Eq '^[A-Za-z0-9._/-]+@([0-9a-f]{40}|[0-9a-f]{64})[[:space:]]+#[[:space:]]*v[0-9]'; then
      unpinned="$unpinned
$file: $ref"
    fi
    case "$ref" in actions/checkout@*) checkout_users="$checkout_users $file" ;; esac
  done < <(grep -E '^[[:space:]]*(-[[:space:]]*)?uses:' "$file")
done <<<"$all_yaml"
if [ -z "$unpinned" ]; then
  pass "third-party actions are pinned to a full commit SHA with a version comment"
else
  fail "third-party actions are pinned to a full commit SHA with a version comment" "$unpinned"
fi

if [ -z "$checkout_users" ]; then
  pass "no workflow or action uses actions/checkout"
else
  fail "no workflow or action uses actions/checkout" "$checkout_users"
fi

# --- Secrets ----------------------------------------------------------------
others=""
while IFS= read -r file; do
  [ -n "$file" ] || continue
  found="$(grep -Eo 'secrets\.[A-Za-z0-9_-]+' "$file" | sort -u | grep -Ev '^secrets\.(app-id|app-private-key)$' || true)"
  [ -z "$found" ] || others="$others
$file: $found"
done <<<"$workflow_files"
if [ -z "$others" ]; then
  pass "workflows reference no secrets other than app-id and app-private-key"
else
  fail "workflows reference no secrets other than app-id and app-private-key" "$others"
fi

# --- Reusable workflows: runner and Node ------------------------------------
bad_runner=""
for file in .github/workflows/promote.yml .github/workflows/promote-trigger.yml .github/workflows/release.yml .github/workflows/selftest.yml; do
  grep -Eq '^[[:space:]]+runs-on: ubuntu-24\.04$' "$file" || bad_runner="$bad_runner $file"
done
if [ -z "$bad_runner" ]; then
  pass "reusable workflows run on ubuntu-24.04"
else
  fail "reusable workflows run on ubuntu-24.04" "$bad_runner"
fi

if grep -Eq '^[[:space:]]+default: "26"$' .github/workflows/release.yml; then
  pass "release workflow defaults to Node 26"
else
  fail "release workflow defaults to Node 26"
fi

# --- release/package.json has exact versions only ----------------------------
inexact="$(jq -r '[(.dependencies, .devDependencies, .optionalDependencies, .overrides) | select(. != null) | .. | strings]
  | map(select(test("^[0-9]+\\.[0-9]+\\.[0-9]+$") | not)) | .[]' release/package.json)"
if [ -z "$inexact" ]; then
  pass "release/package.json has only exact versions"
else
  fail "release/package.json has only exact versions" "$inexact"
fi

if [ "$(jq -r '.dependencies["semantic-release"]' release/package.json)" = 24.2.6 ]; then
  pass "semantic-release is held at 24.2.6"
else
  fail "semantic-release is held at 24.2.6"
fi

if [ -f release/package-lock.json ]; then
  pass "release/package-lock.json exists"
else
  fail "release/package-lock.json exists"
fi

# --- No internal names -------------------------------------------------------
# Words are matched case-insensitively, as whole words (a letter on either
# side means it is part of another word).
words='verinexis otto maeve marker grace evidence pmed a1-release knowledgebase autonomyone
ai-learning-note failure-classification tool/model-used prompt-that-unlocked tried-first-failed
manual-fix-required agent/skill-influence one-line-learning'
hits=""
files="$(find . \( -path ./.git -o -path ./release/node_modules \) -prune -o -type f \
  ! -name package-lock.json ! -name .DS_Store ! -path ./tests/test-hygiene.sh -print | sort)"
while IFS= read -r file; do
  [ -n "$file" ] || continue
  content="$(sed 's#AutonomyOne/engineering-pipeline##g' "$file" | tr -s ' \t-' '---' | tr '[:upper:]' '[:lower:]')"
  for word in $words; do
    pattern="$(printf '%s' "$word" | sed 's#-#[- ]#g')"
    if printf '%s' "$content" | grep -Eq "(^|[^a-z])${pattern}([^a-z]|\$)"; then
      hits="$hits
$file: $word"
    fi
  done
done <<<"$files"
if [ -z "$hits" ]; then
  pass "no internal names anywhere in the repository"
else
  fail "no internal names anywhere in the repository" "$hits"
fi

# Email addresses and App ids.
leaks=""
while IFS= read -r file; do
  [ -n "$file" ] || continue
  if sed 's#AutonomyOne/engineering-pipeline##g' "$file" | grep -Eq '[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+\.[A-Za-z]{2,}'; then
    leaks="$leaks
$file: email address"
  fi
done <<<"$files"
if [ -z "$leaks" ]; then
  pass "no email addresses in the repository"
else
  fail "no email addresses in the repository" "$leaks"
fi

# AutonomyOne appears only as the repository address.
stray="$(grep -rIil autonomyone . --exclude-dir=.git --exclude-dir=node_modules --exclude=package-lock.json --exclude=test-hygiene.sh | while IFS= read -r f; do
  if sed 's#AutonomyOne/engineering-pipeline##g' "$f" | grep -qi autonomyone; then echo "$f"; fi
done)"
if [ -z "$stray" ]; then
  pass "the organisation name appears only in the repository address"
else
  fail "the organisation name appears only in the repository address" "$stray"
fi

# No LICENSE file.
if ls LICENSE* COPYING* >/dev/null 2>&1; then
  fail "no LICENSE file"
else
  pass "no LICENSE file"
fi

finish
