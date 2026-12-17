#!/usr/bin/env bash
# Tests for scripts/promote.sh. The real script runs against real local git
# repositories (a bare "origin" and a clone of it); only `gh` is a stub that
# serves per-case fixture files, applying --jq expressions with the real jq.

set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"

SCRIPT="$ROOT/scripts/promote.sh"
REPO_NAME="acme/widget"
PR_NUMBER=7

if ! command -v jq >/dev/null 2>&1; then
  echo "FAIL: jq is required by the promote tests and was not found on PATH"
  exit 1
fi

# The stub gh. `gh api <path> [--jq <expr>]` is mapped to a fixture file in
# $STUB_FIXTURES and the expression is applied with jq -r. Every path is logged
# to $STUB_LOG.
STUB_BIN="$TMP/stub-bin"
mkdir -p "$STUB_BIN"
cat >"$STUB_BIN/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" != api ] || [ $# -lt 2 ]; then
  echo "stub gh: unsupported call: $*" >&2
  exit 99
fi
path="$2"
shift 2
expr='.'
while [ $# -gt 0 ]; do
  case "$1" in
    --jq) expr="$2"; shift 2 ;;
    *) echo "stub gh: unsupported argument: $1" >&2; exit 99 ;;
  esac
done
echo "$path" >>"$STUB_LOG"
case "$path" in
  repos/*/pulls/*/reviews\?*) jq -r "$expr" "$STUB_FIXTURES/reviews.json" ;;
  repos/*/pulls/*) jq -r "$expr" "$STUB_FIXTURES/pull.json" ;;
  repos/*/commits/*/check-runs\?*)
    query="${path#*\?}"
    name=""
    old_ifs="$IFS"
    IFS='&'
    for pair in $query; do
      case "$pair" in check_name=*) name="${pair#check_name=}" ;; esac
    done
    IFS="$old_ifs"
    name="$(python3 -c 'import sys, urllib.parse; print(urllib.parse.unquote(sys.argv[1]))' "$name")"
    jq --arg name "$name" '.check_runs |= map(select(.name == $name))' "$STUB_FIXTURES/checks.json" | jq -r "$expr"
    ;;
  *) echo "stub gh: unmapped path: $path" >&2; exit 99 ;;
esac
STUB
chmod +x "$STUB_BIN/gh"

# Runs a script from inside the clone.
IN_CLONE="$TMP/in-clone.sh"
cat >"$IN_CLONE" <<'WRAP'
#!/usr/bin/env bash
cd "$1" && exec bash "$2"
WRAP

COMMITS=0
commit_file() { # <repo> <message>
  # The counter keeps every commit distinct, even two made in the same second.
  COMMITS=$((COMMITS + 1))
  echo "$2 #$COMMITS" >>"$1/history"
  git -C "$1" add history
  git -C "$1" commit -q -m "$2"
}

tip() { git -C "$BARE" rev-parse "refs/heads/$1"; }

# new_repo <format>: a bare origin whose main, staging and dev all sit on one
# commit. Sets BARE, SEED, CLONE_DIR, FIX, LOG and C0. The clone is made by
# clone_repo, after the case has pushed what it needs.
new_repo() {
  local dir
  dir="$(mktemp -d "$TMP/case.XXXXXX")"
  BARE="$dir/origin.git"
  SEED="$dir/seed"
  CLONE_DIR="$dir/clone"
  FIX="$dir/fixtures"
  LOG="$dir/gh.log"
  mkdir -p "$FIX"
  : >"$LOG"
  git init -q --bare --object-format="$1" "$BARE"
  git -C "$BARE" symbolic-ref HEAD refs/heads/main
  git init -q --object-format="$1" "$SEED"
  git -C "$SEED" symbolic-ref HEAD refs/heads/main
  commit_file "$SEED" base
  C0="$(git -C "$SEED" rev-parse HEAD)"
  git -C "$SEED" push -q "$BARE" main:refs/heads/main main:refs/heads/staging main:refs/heads/dev
}

# advance <branch>: add a commit on top of the seed's current line and push it
# to the bare repo's <branch>. Sets LAST to the new commit.
advance() {
  commit_file "$SEED" "change on $1"
  LAST="$(git -C "$SEED" rev-parse HEAD)"
  git -C "$SEED" push -q --force "$BARE" "HEAD:refs/heads/$1"
}

clone_repo() { git clone -q "$BARE" "$CLONE_DIR"; }

# write_pull <base> <head> <state> <draft> <merged> <mergeable_state> <sha> [head_repo] [author]
write_pull() {
  PULL_BASE="$1"
  jq -n --arg base "$1" --arg head "$2" --arg state "$3" --arg draft "$4" \
    --arg merged "$5" --arg ms "$6" --arg sha "$7" \
    --arg head_repo "${8:-$REPO_NAME}" --arg author "${9:-author1}" '{
      base: {ref: $base},
      head: {ref: $head, sha: $sha, repo: {full_name: $head_repo}},
      state: $state, draft: ($draft == "true"), merged: ($merged == "true"),
      mergeable_state: $ms, user: {login: $author}
    }' >"$FIX/pull.json"
}

# write_checks <name> <conclusion|null> ...: the check runs of the commit.
write_checks() {
  local json='{"check_runs": []}'
  while [ $# -ge 2 ]; do
    json="$(printf '%s' "$json" | jq --arg name "$1" --arg c "$2" \
      '.check_runs += [{name: $name, conclusion: (if $c == "null" then null else $c end)}]')"
    shift 2
  done
  printf '%s' "$json" >"$FIX/checks.json"
}

# write_reviews <login> <state> <commit> <submitted_at> ...
write_reviews() {
  local json='[]'
  while [ $# -ge 4 ]; do
    json="$(printf '%s' "$json" | jq --arg l "$1" --arg s "$2" --arg c "$3" --arg t "$4" \
      '. += [{user: {login: $l}, state: $s, commit_id: $c, submitted_at: $t}]')"
    shift 4
  done
  printf '%s' "$json" >"$FIX/reviews.json"
}

# run_promote [VAR=value ...]: run the script in the clone. Sets RC, OUT, ERR
# and BEFORE (the base branch tip in the bare repo before the run).
run_promote() {
  BEFORE="$(tip "$PULL_BASE")"
  SUMMARY="$FIX/summary.md"
  : >"$SUMMARY"
  capture env -i PATH="$STUB_BIN:$PATH" HOME="$TMP" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null \
    STUB_FIXTURES="$FIX" STUB_LOG="$LOG" PR="$PR_NUMBER" REPO="$REPO_NAME" GH_TOKEN=unused \
    PROMOTE_POLL_SECONDS=0 GITHUB_STEP_SUMMARY="$SUMMARY" "$@" \
    bash "$IN_CLONE" "$CLONE_DIR" "$SCRIPT"
}

# expect <name> <rc> <phrase> <moved-to-sha|none>: the exit code, a key phrase,
# and whether the base branch in the bare repo moved (and where to).
expect() {
  local name="$1" want_rc="$2" phrase="$3" moved="$4" after
  after="$(tip "$PULL_BASE")"
  if [ "$moved" = none ]; then
    if [ "$after" != "$BEFORE" ]; then
      fail "$name [$FMT]" "base branch $PULL_BASE moved from $BEFORE to $after, wanted it unchanged"
      return
    fi
  elif [ "$after" != "$moved" ]; then
    fail "$name [$FMT]" "base branch $PULL_BASE is at $after, wanted $moved"
    return
  fi
  if check "$name [$FMT]" "$want_rc" "$phrase"; then :; fi
}

run_suite() {
  local fmt="$1" head approved_at older_sha
  FMT="$fmt"

  # --- dev -> staging -------------------------------------------------------
  new_repo "$fmt"; advance dev; head="$LAST"; clone_repo
  write_pull staging dev open false false clean "$head"
  write_checks lint-and-test success
  run_promote
  expect "dev to staging: happy path" 0 "Promoted staging to $head (PR #$PR_NUMBER)" "$head"
  if grep -q "Promoted \`staging\` to \`${head:0:7}\`" "$FIX/summary.md" && grep -q "change on dev" "$FIX/summary.md"; then
    pass "dev to staging: step summary lists the promoted commits [$fmt]"
  else
    fail "dev to staging: step summary lists the promoted commits [$fmt]" "$(cat "$FIX/summary.md")"
  fi
  if grep -q '/reviews' "$LOG"; then
    fail "dev to staging: reviews are not consulted [$fmt]" "reviews endpoint was called"
  else
    pass "dev to staging: reviews are not consulted [$fmt]"
  fi

  new_repo "$fmt"; advance dev; head="$LAST"; clone_repo
  write_pull staging dev open false false has_hooks "$head"
  write_checks lint-and-test success
  run_promote
  expect "mergeable state has_hooks is accepted" 0 "Promoted staging to $head" "$head"

  # --- staging -> main ------------------------------------------------------
  new_repo "$fmt"; advance dev; head="$LAST"; git -C "$SEED" push -q "$BARE" "HEAD:refs/heads/staging"; clone_repo
  write_pull main staging open false false clean "$head"
  write_checks lint-and-test success
  write_reviews reviewer1 APPROVED "$head" 2026-01-02T10:00:00Z
  run_promote
  expect "staging to main: approval of the exact head commit" 0 "Approved by reviewer1" "$head"

  new_repo "$fmt"; advance dev; head="$LAST"; git -C "$SEED" push -q "$BARE" "HEAD:refs/heads/staging"; clone_repo
  write_pull main staging open false false clean "$head"
  write_checks lint-and-test success
  write_reviews reviewer1 APPROVED "$head" 2026-01-02T10:00:00Z reviewer2 CHANGES_REQUESTED "$head" 2026-01-02T11:00:00Z
  run_promote
  expect "staging to main: another reviewer's rejection does not remove an approval" 0 "Approved by reviewer1" "$head"

  new_repo "$fmt"; advance dev; head="$LAST"; git -C "$SEED" push -q "$BARE" "HEAD:refs/heads/staging"; clone_repo
  write_pull main staging open false false clean "$head"
  write_checks lint-and-test success
  write_reviews reviewer1 CHANGES_REQUESTED "$head" 2026-01-02T10:00:00Z reviewer1 APPROVED "$head" 2026-01-02T11:00:00Z
  run_promote
  expect "staging to main: a later approval replaces earlier changes requested" 0 "Approved by reviewer1" "$head"

  new_repo "$fmt"; advance dev; head="$LAST"; git -C "$SEED" push -q "$BARE" "HEAD:refs/heads/staging"; clone_repo
  write_pull main staging open false false clean "$head"
  write_checks lint-and-test success
  write_reviews reviewer1 APPROVED "$head" 2026-01-02T10:00:00Z reviewer1 COMMENTED "$head" 2026-01-02T11:00:00Z
  run_promote
  expect "staging to main: a later comment does not remove an approval" 0 "Approved by reviewer1" "$head"

  new_repo "$fmt"; advance dev; head="$LAST"; git -C "$SEED" push -q "$BARE" "HEAD:refs/heads/staging"; clone_repo
  write_pull main staging open false false clean "$head"
  write_checks lint-and-test success
  write_reviews reviewer1 APPROVED "$head" 2026-01-02T10:00:00Z reviewer2 APPROVED "$head" 2026-01-02T10:30:00Z
  run_promote
  expect "staging to main: two approvers are both named" 0 "Approved by reviewer1, reviewer2" "$head"

  new_repo "$fmt"; advance dev; head="$LAST"; git -C "$SEED" push -q "$BARE" "HEAD:refs/heads/staging"; clone_repo
  write_pull main staging open false false clean "$head"
  write_checks lint-and-test success
  write_reviews
  run_promote
  expect "main: no approval" 1 "has no approval of $head from anyone other than author1" none

  new_repo "$fmt"; advance dev; head="$LAST"; git -C "$SEED" push -q "$BARE" "HEAD:refs/heads/staging"; clone_repo
  write_pull main staging open false false clean "$head"
  write_checks lint-and-test success
  write_reviews author1 APPROVED "$head" 2026-01-02T10:00:00Z
  run_promote
  expect "main: approval only from the author" 1 "has no approval of $head from anyone other than author1" none

  new_repo "$fmt"; older_sha="$C0"; advance dev; head="$LAST"; git -C "$SEED" push -q "$BARE" "HEAD:refs/heads/staging"; clone_repo
  write_pull main staging open false false clean "$head"
  write_checks lint-and-test success
  write_reviews reviewer1 APPROVED "$older_sha" 2026-01-02T10:00:00Z
  run_promote
  expect "main: approval of an older commit" 1 "has no approval of $head" none

  new_repo "$fmt"; advance dev; head="$LAST"; git -C "$SEED" push -q "$BARE" "HEAD:refs/heads/staging"; clone_repo
  write_pull main staging open false false clean "$head"
  write_checks lint-and-test success
  approved_at=2026-01-02T10:00:00Z
  write_reviews reviewer1 APPROVED "$head" "$approved_at" reviewer1 CHANGES_REQUESTED "$head" 2026-01-02T11:00:00Z
  run_promote
  expect "main: approved, then changes requested by the same reviewer" 1 "has no approval of $head" none

  new_repo "$fmt"; advance dev; head="$LAST"; git -C "$SEED" push -q "$BARE" "HEAD:refs/heads/staging"; clone_repo
  write_pull main staging open false false clean "$head"
  write_checks lint-and-test failure
  write_reviews reviewer1 APPROVED "$head" 2026-01-02T10:00:00Z
  run_promote
  expect "main: approved but CI failed" 1 "lint-and-test on $head is 'failure'" none

  # --- refusals before any check --------------------------------------------
  new_repo "$fmt"; advance dev; head="$LAST"; clone_repo
  write_pull main dev open false false clean "$head"
  write_checks lint-and-test success
  run_promote
  expect "wrong branch pair: dev to main" 1 "PR #$PR_NUMBER is dev -> main; Promote only merges dev -> staging or staging -> main" none

  new_repo "$fmt"; advance dev; head="$LAST"; clone_repo
  write_pull dev staging open false false clean "$head"
  write_checks lint-and-test success
  run_promote
  expect "wrong branch pair: staging to dev" 1 "is staging -> dev" none

  new_repo "$fmt"; advance dev; head="$LAST"; clone_repo
  write_pull staging dev open false false clean "$head" someone/widget
  write_checks lint-and-test success
  run_promote
  expect "head from a fork" 1 "PR #$PR_NUMBER comes from someone/widget, not $REPO_NAME" none

  new_repo "$fmt"; advance dev; head="$LAST"; clone_repo
  write_pull staging dev closed false false clean "$head"
  write_checks lint-and-test success
  run_promote
  expect "closed unmerged" 1 "PR #$PR_NUMBER is closed" none

  new_repo "$fmt"; advance dev; head="$LAST"; git -C "$SEED" push -q "$BARE" "HEAD:refs/heads/staging"; clone_repo
  write_pull staging dev closed false true unknown "$head"
  write_checks lint-and-test success
  run_promote
  expect "merged and already promoted: nothing to do" 0 "PR #$PR_NUMBER is already promoted; nothing to do" none

  new_repo "$fmt"; advance dev; head="$LAST"; clone_repo
  write_pull staging dev closed false true unknown "$head"
  write_checks lint-and-test success
  run_promote
  expect "merged without Promote" 1 "was merged without Promote" none

  new_repo "$fmt"; advance dev; head="$LAST"; clone_repo
  write_pull staging dev open true false clean "$head"
  write_checks lint-and-test success
  run_promote
  expect "draft" 1 "PR #$PR_NUMBER is a draft" none

  new_repo "$fmt"; advance dev; head="$LAST"; clone_repo
  write_pull staging dev open false false blocked "$head"
  write_checks lint-and-test success
  run_promote
  expect "mergeable state blocked" 1 "isn't mergeable under the staging ruleset (state: blocked)" none
  polls="$(grep -c 'pulls/7$' "$LOG")"
  if [ "$polls" -ge 6 ]; then
    pass "mergeable state blocked: polled before giving up [$fmt]"
  else
    fail "mergeable state blocked: polled before giving up [$fmt]" "pull request read $polls times"
  fi

  new_repo "$fmt"; advance dev; head="$LAST"; clone_repo
  write_pull staging dev open false false unknown "$head"
  write_checks lint-and-test success
  run_promote
  expect "mergeable state unknown" 1 "(state: unknown)" none

  # --- CI check -------------------------------------------------------------
  new_repo "$fmt"; advance dev; head="$LAST"; clone_repo
  write_pull staging dev open false false clean "$head"
  write_checks
  run_promote
  expect "check missing" 1 "lint-and-test on $head is 'missing'" none

  new_repo "$fmt"; advance dev; head="$LAST"; clone_repo
  write_pull staging dev open false false clean "$head"
  write_checks lint-and-test failure
  run_promote
  expect "check failed" 1 "lint-and-test on $head is 'failure'" none

  new_repo "$fmt"; advance dev; head="$LAST"; clone_repo
  write_pull staging dev open false false clean "$head"
  write_checks lint-and-test "null"
  run_promote
  expect "check pending" 1 "lint-and-test on $head is 'pending'" none

  new_repo "$fmt"; advance dev; head="$LAST"; clone_repo
  write_pull staging dev open false false clean "$head"
  write_checks lint-and-test success lint-and-test failure
  run_promote
  expect "check: any non-success run blocks" 1 "lint-and-test on $head is 'failure'" none

  new_repo "$fmt"; advance dev; head="$LAST"; clone_repo
  write_pull staging dev open false false clean "$head"
  write_checks build success
  run_promote
  expect "REQUIRED_CHECK unset: another check does not count" 1 "lint-and-test on $head is 'missing'" none

  new_repo "$fmt"; advance dev; head="$LAST"; clone_repo
  write_pull staging dev open false false clean "$head"
  write_checks build success
  run_promote REQUIRED_CHECK=build
  expect "REQUIRED_CHECK override is honoured" 0 "Promoted staging to $head" "$head"
  if grep -q 'check_name=build&' "$LOG"; then
    pass "REQUIRED_CHECK override is the one queried [$fmt]"
  else
    fail "REQUIRED_CHECK override is the one queried [$fmt]" "$(grep check-runs "$LOG")"
  fi

  new_repo "$fmt"; advance dev; head="$LAST"; clone_repo
  write_pull staging dev open false false clean "$head"
  write_checks build failure
  run_promote REQUIRED_CHECK=build
  expect "REQUIRED_CHECK override: failure named in the message" 1 "build on $head is 'failure'" none

  new_repo "$fmt"; advance dev; head="$LAST"; clone_repo
  write_pull staging dev open false false clean "$head"
  write_checks "ci / unit tests" success
  run_promote "REQUIRED_CHECK=ci / unit tests"
  expect "REQUIRED_CHECK with spaces and a slash" 0 "Promoted staging to $head" "$head"

  # --- git state ------------------------------------------------------------
  # The pull request names a commit that was on dev but no longer is.
  new_repo "$fmt"; advance dev; head="$LAST"
  git -C "$SEED" push -q "$BARE" "HEAD:refs/heads/old-dev"
  git -C "$SEED" reset -q --hard "$C0"
  advance dev
  clone_repo
  write_pull staging dev open false false clean "$head"
  write_checks lint-and-test success
  run_promote
  expect "head sha is no longer on the head branch" 1 "$head is no longer on dev; re-run Promote" none

  # staging has a commit of its own that dev lacks.
  new_repo "$fmt"; advance staging
  git -C "$SEED" reset -q --hard "$C0"
  advance dev; head="$LAST"
  clone_repo
  write_pull staging dev open false false clean "$head"
  write_checks lint-and-test success
  run_promote
  expect "base has a commit the head lacks: not a fast-forward" 1 "staging has commits that $head doesn't contain, so this isn't a fast-forward" none

  # Running twice: the second run finds the pull request merged.
  new_repo "$fmt"; advance dev; head="$LAST"; clone_repo
  write_pull staging dev open false false clean "$head"
  write_checks lint-and-test success
  run_promote
  expect "run twice: first run promotes" 0 "Promoted staging to $head" "$head"
  write_pull staging dev closed false true unknown "$head"
  run_promote
  expect "run twice: second run is a no-op" 0 "is already promoted; nothing to do" "$head"

  # Missing inputs.
  new_repo "$fmt"; advance dev; clone_repo
  PULL_BASE=staging
  BEFORE="$(tip staging)"
  capture env -i PATH="$STUB_BIN:$PATH" HOME="$TMP" REPO="$REPO_NAME" bash "$IN_CLONE" "$CLONE_DIR" "$SCRIPT"
  expect "PR must be set" 1 "PR must be set to the promotion pull request number" none
  capture env -i PATH="$STUB_BIN:$PATH" HOME="$TMP" PR=1 bash "$IN_CLONE" "$CLONE_DIR" "$SCRIPT"
  expect "REPO must be set" 1 "REPO must be set to owner/name" none
}

for format in sha1 sha256; do
  echo "-- object format: $format"
  run_suite "$format"
done

finish
