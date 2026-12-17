# shellcheck shell=bash
# Shared helpers for the test files. Source this file; it is not a test.
# Written for bash 3.2 (macOS) and later.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export ROOT
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PASSES=0
FAILS=0

# Git needs an identity to commit, and must ignore the machine's own config.
export GIT_AUTHOR_NAME=tester GIT_AUTHOR_EMAIL=none
export GIT_COMMITTER_NAME=tester GIT_COMMITTER_EMAIL=none
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

pass() {
  PASSES=$((PASSES + 1))
  echo "PASS: $1"
}

fail() {
  FAILS=$((FAILS + 1))
  echo "FAIL: $1"
  shift
  local line
  for line in "$@"; do
    echo "      $line"
  done
}

# capture <command...>: run it and set RC, OUT (stdout) and ERR (stderr).
capture() {
  local out="$TMP/capture.out" err="$TMP/capture.err"
  RC=0
  "$@" >"$out" 2>"$err" || RC=$?
  OUT="$(cat "$out")"
  ERR="$(cat "$err")"
}

# check <name> <expected rc> <phrase>: compare RC from capture, and look for
# the phrase (a fixed string) in the combined output. An empty phrase skips
# the phrase check.
check() {
  local name="$1" want_rc="$2" phrase="$3"
  if [ "$RC" -ne "$want_rc" ]; then
    fail "$name" "exit code $RC, wanted $want_rc" "stdout: $OUT" "stderr: $ERR"
    return 1
  fi
  if [ -n "$phrase" ]; then
    case "$OUT
$ERR" in
      *"$phrase"*) ;;
      *)
        fail "$name" "output lacks: $phrase" "stdout: $OUT" "stderr: $ERR"
        return 1
        ;;
    esac
  fi
  pass "$name"
}

# finish: print the totals and exit non-zero if anything failed.
finish() {
  echo "$PASSES passed, $FAILS failed"
  [ "$FAILS" -eq 0 ]
}
