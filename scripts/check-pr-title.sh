#!/usr/bin/env bash
# Validate that a pull request title is a Conventional Commit header.
#
# Env (all optional):
#   PR_TITLE             the title; otherwise read from the pull request event
#                        file at GITHUB_EVENT_PATH; with neither set the check
#                        is skipped
#   PR_TITLE_TYPES       allowed types, separated by | (default:
#                        feat|fix|perf|refactor|docs|test|build|ci|chore|style|revert)
#   PR_TITLE_MAX_LENGTH  maximum title length (default: 72)
#
# Local use: PR_TITLE="feat: add upload" bash scripts/check-pr-title.sh

set -euo pipefail

title="${PR_TITLE:-}"
if [ -z "$title" ]; then
  if [ -z "${GITHUB_EVENT_PATH:-}" ]; then
    echo "check-pr-title: skipped; PR_TITLE/GITHUB_EVENT_PATH not set"
    exit 0
  fi
  title="$(python3 -c 'import json, sys; print((json.load(open(sys.argv[1])).get("pull_request") or {}).get("title") or "")' "$GITHUB_EVENT_PATH")"
fi

types="${PR_TITLE_TYPES:-feat|fix|perf|refactor|docs|test|build|ci|chore|style|revert}"
max_length="${PR_TITLE_MAX_LENGTH:-72}"
if ! printf '%s' "$title" | grep -Eq "^(${types})(\([a-z0-9._/-]+\))?!?: [^ ]"; then
  echo "PR title is not a Conventional Commit header: ${title}" >&2
  echo "Expected '<type>(<scope>)!: <summary>' with type one of: ${types//|/, }" >&2
  exit 1
fi

if [ "${#title}" -gt "$max_length" ]; then
  echo "PR title is ${#title} characters; keep it to ${max_length} or fewer" >&2
  exit 1
fi

echo "PR title is a valid Conventional Commit header"
