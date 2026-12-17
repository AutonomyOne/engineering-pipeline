#!/usr/bin/env bash
# Tests for scripts/checkout.sh against a local file:// remote.

set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"

SCRIPT="$ROOT/scripts/checkout.sh"
TOKEN_VALUE="$(printf 't%.0s' $(seq 1 100))"

# make_remote <format>: build $SERVER/acme/widget with main (two commits, a tag)
# and a feature branch. Sets SERVER, SHA (tip of main) and FEATURE_SHA.
make_remote() {
  local fmt="$1" dir
  dir="$(mktemp -d "$TMP/remote.XXXXXX")"
  SERVER="$dir/server"
  mkdir -p "$SERVER/acme"
  git init -q --bare --object-format="$fmt" "$SERVER/acme/widget"
  git -C "$SERVER/acme/widget" symbolic-ref HEAD refs/heads/main
  git init -q --object-format="$fmt" "$dir/seed"
  git -C "$dir/seed" symbolic-ref HEAD refs/heads/main
  echo one >"$dir/seed/file"
  git -C "$dir/seed" add file
  git -C "$dir/seed" commit -q -m one
  git -C "$dir/seed" tag v1.0.0
  echo two >"$dir/seed/file"
  git -C "$dir/seed" commit -q -am two
  SHA="$(git -C "$dir/seed" rev-parse HEAD)"
  git -C "$dir/seed" checkout -q -b feature
  echo three >"$dir/seed/other"
  git -C "$dir/seed" add other
  git -C "$dir/seed" commit -q -m three
  FEATURE_SHA="$(git -C "$dir/seed" rev-parse HEAD)"
  git -C "$dir/seed" push -q "$SERVER/acme/widget" main feature v1.0.0
}

# run_checkout <workspace> <sha> [VAR=value ...]
run_checkout() {
  local ws="$1" sha="$2"
  shift 2
  capture env -i PATH="$PATH" HOME="$TMP" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null \
    GITHUB_SHA="$sha" GITHUB_WORKSPACE="$ws" GITHUB_SERVER_URL="file://$SERVER" \
    GITHUB_REPOSITORY=acme/widget GITHUB_REF_NAME=main TOKEN="$TOKEN_VALUE" "$@" bash "$SCRIPT"
}

expected_auth="$(python3 -c 'import base64,sys; print(base64.b64encode(b"x-access-token:" + sys.argv[1].encode()).decode())' "$TOKEN_VALUE")"

for fmt in sha1 sha256; do
  make_remote "$fmt"

  # Shallow, the default.
  ws="$(mktemp -d "$TMP/ws.XXXXXX")"
  run_checkout "$ws" "$SHA"
  name="$fmt shallow (default)"
  if [ "$RC" -ne 0 ]; then
    fail "$name" "exit code $RC" "stdout: $OUT" "stderr: $ERR"
  else
    problems=""
    [ "$(git -C "$ws" rev-parse HEAD)" = "$SHA" ] || problems="$problems HEAD-is-not-GITHUB_SHA;"
    [ "$(git -C "$ws" rev-parse --show-object-format)" = "$fmt" ] || problems="$problems wrong-object-format;"
    git -C "$ws" symbolic-ref -q HEAD >/dev/null && problems="$problems HEAD-not-detached;"
    [ "$(git -C "$ws" rev-parse --is-shallow-repository)" = true ] || problems="$problems not-shallow;"
    [ -z "$(git -C "$ws" tag)" ] || problems="$problems tags-fetched;"
    [ "$(git -C "$ws" config --local "http.file://$SERVER/.extraheader")" = "AUTHORIZATION: basic $expected_auth" ] || problems="$problems wrong-extraheader;"
    case "$OUT" in *"::add-mask::$expected_auth"*) ;; *) problems="$problems token-not-masked;" ;; esac
    if [ -z "$problems" ]; then pass "$name"; else fail "$name" "$problems"; fi
  fi

  # Shallow, at the tip of another branch.
  ws="$(mktemp -d "$TMP/ws.XXXXXX")"
  run_checkout "$ws" "$FEATURE_SHA" CHECKOUT_DEPTH=shallow
  if [ "$RC" -eq 0 ] && [ "$(git -C "$ws" rev-parse HEAD)" = "$FEATURE_SHA" ]; then
    pass "$fmt shallow: checks out any reachable commit"
  else
    fail "$fmt shallow: checks out any reachable commit" "exit code $RC" "stderr: $ERR"
  fi

  # Full.
  ws="$(mktemp -d "$TMP/ws.XXXXXX")"
  run_checkout "$ws" "$SHA" CHECKOUT_DEPTH=full
  name="$fmt full"
  if [ "$RC" -ne 0 ]; then
    fail "$name" "exit code $RC" "stdout: $OUT" "stderr: $ERR"
  else
    problems=""
    [ "$(git -C "$ws" rev-parse HEAD)" = "$SHA" ] || problems="$problems HEAD-is-not-GITHUB_SHA;"
    [ "$(git -C "$ws" rev-parse --show-object-format)" = "$fmt" ] || problems="$problems wrong-object-format;"
    [ "$(git -C "$ws" symbolic-ref --short HEAD)" = main ] || problems="$problems not-on-GITHUB_REF_NAME;"
    [ "$(git -C "$ws" rev-parse --is-shallow-repository)" = false ] || problems="$problems shallow;"
    [ "$(git -C "$ws" tag)" = v1.0.0 ] || problems="$problems tag-missing;"
    [ "$(git -C "$ws" rev-parse refs/remotes/origin/feature)" = "$FEATURE_SHA" ] || problems="$problems feature-branch-missing;"
    [ "$(git -C "$ws" rev-parse refs/remotes/origin/main)" = "$SHA" ] || problems="$problems main-branch-missing;"
    [ "$(git -C "$ws" config --local "http.file://$SERVER/.extraheader")" = "AUTHORIZATION: basic $expected_auth" ] || problems="$problems wrong-extraheader;"
    if [ -z "$problems" ]; then pass "$name"; else fail "$name" "$problems"; fi
  fi

  # Refusals.
  ws="$(mktemp -d "$TMP/ws.XXXXXX")"
  git init -q "$ws"
  run_checkout "$ws" "$SHA"
  check "$fmt: refuses a workspace that already has a .git" 1 "already has a .git"

  ws="$(mktemp -d "$TMP/ws.XXXXXX")"
  run_checkout "$ws" "abc123"
  check "$fmt: refuses a GITHUB_SHA of the wrong length" 1 "GITHUB_SHA has 6 characters; expected 40 (sha1) or 64 (sha256)"
  if [ ! -e "$ws/.git" ]; then
    pass "$fmt: wrong length leaves the workspace untouched"
  else
    fail "$fmt: wrong length leaves the workspace untouched"
  fi

  # A commit the remote does not have fails the fetch.
  ws="$(mktemp -d "$TMP/ws.XXXXXX")"
  run_checkout "$ws" "$(printf '0%.0s' $(seq 1 ${#SHA}))"
  if [ "$RC" -ne 0 ]; then pass "$fmt: a commit the remote lacks fails"; else fail "$fmt: a commit the remote lacks fails" "exit code 0"; fi

  ws="$(mktemp -d "$TMP/ws.XXXXXX")"
  run_checkout "$ws" "$SHA" CHECKOUT_DEPTH=deep
  check "$fmt: refuses an unknown depth" 1 "CHECKOUT_DEPTH must be shallow or full"

  ws="$(mktemp -d "$TMP/ws.XXXXXX")"
  run_checkout "$ws" "$SHA" TOKEN=
  check "$fmt: refuses an empty token" 1 "TOKEN must be set"
done

finish
