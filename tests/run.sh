#!/usr/bin/env bash
# Run every tests/test-*.sh and exit non-zero if any of them fails.
# Needs bash, git, jq and python3.

set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"

for tool in git jq python3; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "tests/run.sh: $tool is required but was not found on PATH" >&2
    exit 2
  fi
done

failed=0
for test_file in "$here"/test-*.sh; do
  echo "== $(basename "$test_file")"
  bash "$test_file" || failed=$((failed + 1))
done

if [ "$failed" -ne 0 ]; then
  echo "$failed test file(s) failed" >&2
  exit 1
fi
echo "all test files passed"
