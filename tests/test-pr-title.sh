#!/usr/bin/env bash
# Tests for scripts/check-pr-title.sh.

set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"

SCRIPT="$ROOT/scripts/check-pr-title.sh"

# title_check <name> <rc> <phrase> <title> [VAR=value ...]
title_check() {
  local name="$1" want="$2" phrase="$3" title="$4"
  shift 4
  capture env -i PATH="$PATH" PR_TITLE="$title" "$@" bash "$SCRIPT"
  check "$name" "$want" "$phrase"
}

valid="PR title is a valid Conventional Commit header"
invalid="PR title is not a Conventional Commit header"

title_check "valid: type only" 0 "$valid" "feat: add upload"
title_check "valid: type and scope" 0 "$valid" "fix(api): handle empty body"
title_check "valid: breaking mark" 0 "$valid" "feat!: drop the old endpoint"
title_check "valid: scope and breaking mark" 0 "$valid" "refactor(core/utils)!: split helpers"
title_check "valid: scope with dots and dashes" 0 "$valid" "chore(dev-deps.tools): bump"
for type in feat fix perf refactor docs test build ci chore style revert; do
  title_check "valid: type $type" 0 "$valid" "$type: something"
done

title_check "invalid: no type" 1 "$invalid" "add upload"
title_check "invalid: unknown type" 1 "$invalid" "feature: add upload"
title_check "invalid: upper-case type" 1 "$invalid" "Feat: add upload"
title_check "invalid: no colon" 1 "$invalid" "feat add upload"
title_check "invalid: no space after colon" 1 "$invalid" "feat:add upload"
title_check "invalid: two spaces after colon" 1 "$invalid" "feat:  add upload"
title_check "invalid: upper-case scope" 1 "$invalid" "feat(Api): add upload"
title_check "invalid: empty scope" 1 "$invalid" "feat(): add upload"
title_check "invalid: space before colon" 1 "$invalid" "feat : add upload"
title_check "invalid: message lists the types" 1 "type one of: feat, fix, perf, refactor, docs, test, build, ci, chore, style, revert" "nope"

# 6 characters of "feat: " plus the rest.
pad66="$(printf 'a%.0s' $(seq 1 66))"
pad67="${pad66}a"
title_check "length: exactly 72 passes" 0 "$valid" "feat: $pad66"
title_check "length: 73 fails" 1 "PR title is 73 characters; keep it to 72 or fewer" "feat: $pad67"

# Empty title: not skipped when it comes from an event file.
event="$TMP/event-empty.json"
printf '{"pull_request": {"title": ""}}' >"$event"
capture env -i PATH="$PATH" GITHUB_EVENT_PATH="$event" bash "$SCRIPT"
check "event: empty title fails" 1 "$invalid"

printf '{"pull_request": {"title": "fix(api): from the event"}}' >"$TMP/event-ok.json"
capture env -i PATH="$PATH" GITHUB_EVENT_PATH="$TMP/event-ok.json" bash "$SCRIPT"
check "event: title read from the event file" 0 "$valid"

printf '{"pull_request": {"title": "not conventional"}}' >"$TMP/event-bad.json"
capture env -i PATH="$PATH" GITHUB_EVENT_PATH="$TMP/event-bad.json" bash "$SCRIPT"
check "event: bad title fails" 1 "not conventional"

printf '{"ref": "refs/heads/main"}' >"$TMP/event-push.json"
capture env -i PATH="$PATH" GITHUB_EVENT_PATH="$TMP/event-push.json" bash "$SCRIPT"
check "event: no pull request fails" 1 "$invalid"

capture env -i PATH="$PATH" PR_TITLE="" bash "$SCRIPT"
check "skipped: nothing set" 0 "check-pr-title: skipped; PR_TITLE/GITHUB_EVENT_PATH not set"

capture env -i PATH="$PATH" PR_TITLE="fix: from the variable" GITHUB_EVENT_PATH="$TMP/event-bad.json" bash "$SCRIPT"
check "PR_TITLE wins over the event file" 0 "$valid"

title_check "override types: custom type accepted" 0 "$valid" "hotfix: patch" PR_TITLE_TYPES='deploy|hotfix'
title_check "override types: default type refused" 1 "type one of: deploy, hotfix" "feat: patch" PR_TITLE_TYPES='deploy|hotfix'
title_check "override max length: too long" 1 "PR title is 18 characters; keep it to 15 or fewer" "feat: 14 chars xyz" PR_TITLE_MAX_LENGTH=15
title_check "override max length: longer limit passes" 0 "$valid" "feat: $pad67" PR_TITLE_MAX_LENGTH=100

finish
