#!/usr/bin/env bash
# Tests for scripts/check-pr-body-section.sh.

set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"

SCRIPT="$ROOT/scripts/check-pr-body-section.sh"
FIX="$ROOT/tests/fixtures"
HEADINGS="$FIX/headings.txt"
LEVELS="$FIX/risk-levels.txt"

# section_check <name> <rc> <phrase> <body file> [VAR=value ...]
# Runs with the standard configuration; extra VAR=value arguments override it.
section_check() {
  local name="$1" want="$2" phrase="$3" body="$4"
  shift 4
  capture env -i PATH="$PATH" \
    SECTION_TITLE="Change Record" HEADINGS_FILE="$HEADINGS" \
    ENUM_HEADING="Risk level" ENUM_VALUES_FILE="$LEVELS" \
    PR_BODY_FILE="$body" "$@" bash "$SCRIPT"
  check "$name" "$want" "$phrase"
}

# body <file> <text>: write a body file.
body() { printf '%s\n' "$2" >"$1"; }

body "$TMP/no-section.md" "Just a description.

## Notes

- **Risk level:** low"
body "$TMP/missing-heading.md" "## Change Record

- **Risk level:** low
- **Checked by:** someone"
body "$TMP/placeholder-angle.md" "## Change Record

- **Risk level:** low
- **Rollback plan:** <describe how to undo>
- **Checked by:** someone"
body "$TMP/placeholder-tbd.md" "## Change Record

- **Risk level:** low
- **Rollback plan:** TBD
- **Checked by:** someone"
body "$TMP/placeholder-todo.md" "## Change Record

- **Risk level:** low
- **Rollback plan:** todo
- **Checked by:** someone"
body "$TMP/placeholder-qs.md" "## Change Record

- **Risk level:** low
- **Rollback plan:** ???
- **Checked by:** someone"
body "$TMP/empty-value.md" "## Change Record

- **Risk level:** low
- **Checked by:** someone
- **Rollback plan:**

## Notes"
body "$TMP/outside.md" "## Change Record

- **Risk level:** low
- **Checked by:** someone

## Notes

- **Rollback plan:** only in another section"
long="$(printf 'x%.0s' $(seq 1 181))"
body "$TMP/too-long.md" "## Change Record

- **Risk level:** low
- **Rollback plan:** $long
- **Checked by:** someone"
exact="$(printf 'x%.0s' $(seq 1 180))"
body "$TMP/exact-length.md" "## Change Record

- **Risk level:** low
- **Rollback plan:** $exact
- **Checked by:** someone"
body "$TMP/bad-enum.md" "## Change Record

- **Risk level:** Extreme
- **Rollback plan:** Revert
- **Checked by:** someone"
body "$TMP/star-bullets.md" "## change record

* **Risk level:** HIGH
* **Rollback plan:** Revert
* **Checked by:** someone"
body "$TMP/section-last.md" "intro
## Change Record
- **Risk level:** medium
- **Rollback plan:** Revert
- **Checked by:** someone"
body "$TMP/regex-title.md" "## Change (Record)+

- **Risk level:** low
- **Rollback plan:** Revert
- **Checked by:** someone"

ok="Change Record present and structurally valid"

section_check "valid body" 0 "$ok" "$FIX/body-valid.md"
section_check "valid: star bullets, upper-case enum, section title in other case" 0 "$ok" "$TMP/star-bullets.md"
section_check "valid: section at the end with no blank lines" 0 "$ok" "$TMP/section-last.md"
section_check "valid: value of exactly 180 characters" 0 "$ok" "$TMP/exact-length.md"
section_check "missing section" 1 "PR body is missing required section: ## Change Record" "$TMP/no-section.md"
section_check "headings outside the section do not count" 1 "Change Record missing heading: Rollback plan" "$TMP/outside.md"
section_check "missing heading" 1 "Change Record missing heading: Rollback plan" "$TMP/missing-heading.md"
section_check "placeholder with angle brackets" 1 "Change Record heading needs a real short value: Rollback plan" "$TMP/placeholder-angle.md"
section_check "placeholder tbd" 1 "Change Record heading needs a real short value: Rollback plan" "$TMP/placeholder-tbd.md"
section_check "placeholder todo" 1 "Change Record heading needs a real short value: Rollback plan" "$TMP/placeholder-todo.md"
section_check "placeholder ???" 1 "Change Record heading needs a real short value: Rollback plan" "$TMP/placeholder-qs.md"
section_check "empty value on the last bullet" 1 "Change Record missing heading: Rollback plan" "$TMP/empty-value.md"
section_check "value too long" 1 "Change Record value is too long (Rollback plan); keep it under 180 chars" "$TMP/too-long.md"
section_check "MAX_VALUE_LENGTH override" 1 "keep it under 10 chars" "$FIX/body-valid.md" MAX_VALUE_LENGTH=10
section_check "bad enum value" 1 "Invalid risk level: 'Extreme'. Allowed: high, low, medium" "$TMP/bad-enum.md"
section_check "enum off: any value passes" 0 "$ok" "$TMP/bad-enum.md" ENUM_HEADING= ENUM_VALUES_FILE=
section_check "section title is matched literally" 0 "Change (Record)+ present and structurally valid" "$TMP/regex-title.md" SECTION_TITLE="Change (Record)+"
section_check "regex characters in the title do not match other text" 1 "missing required section: ## Chang." "$FIX/body-valid.md" SECTION_TITLE="Chang."

# Skipped path: no body source at all.
capture env -i PATH="$PATH" SECTION_TITLE="Change Record" HEADINGS_FILE="$HEADINGS" bash "$SCRIPT"
check "skipped: no body source" 0 "check-pr-body-section: skipped; PR_BODY_FILE/GITHUB_EVENT_PATH not set"

# Body read from an event file.
jq -n --rawfile b "$FIX/body-valid.md" '{pull_request: {body: $b}}' >"$TMP/event-ok.json"
capture env -i PATH="$PATH" SECTION_TITLE="Change Record" HEADINGS_FILE="$HEADINGS" \
  ENUM_HEADING="Risk level" ENUM_VALUES_FILE="$LEVELS" GITHUB_EVENT_PATH="$TMP/event-ok.json" bash "$SCRIPT"
check "event: body read from GITHUB_EVENT_PATH" 0 "$ok"

printf '{"pull_request": {"body": null}}' >"$TMP/event-null.json"
capture env -i PATH="$PATH" SECTION_TITLE="Change Record" HEADINGS_FILE="$HEADINGS" GITHUB_EVENT_PATH="$TMP/event-null.json" bash "$SCRIPT"
check "event: null body is a missing section" 1 "PR body is missing required section: ## Change Record"

printf '{"ref": "refs/heads/main"}' >"$TMP/event-push.json"
capture env -i PATH="$PATH" SECTION_TITLE="Change Record" HEADINGS_FILE="$HEADINGS" GITHUB_EVENT_PATH="$TMP/event-push.json" bash "$SCRIPT"
check "event: no pull request is a missing section" 1 "PR body is missing required section"

capture env -i PATH="$PATH" SECTION_TITLE="Change Record" HEADINGS_FILE="$HEADINGS" \
  ENUM_HEADING="Risk level" ENUM_VALUES_FILE="$LEVELS" PR_BODY_FILE="$FIX/body-valid.md" GITHUB_EVENT_PATH="$TMP/event-null.json" bash "$SCRIPT"
check "PR_BODY_FILE wins over the event file" 0 "$ok"

# Configuration errors exit 2.
capture env -i PATH="$PATH" HEADINGS_FILE="$HEADINGS" PR_BODY_FILE="$FIX/body-valid.md" bash "$SCRIPT"
check "config: SECTION_TITLE missing" 2 "SECTION_TITLE must be set"
capture env -i PATH="$PATH" SECTION_TITLE="Change Record" PR_BODY_FILE="$FIX/body-valid.md" bash "$SCRIPT"
check "config: HEADINGS_FILE missing" 2 "HEADINGS_FILE must be set"
capture env -i PATH="$PATH" SECTION_TITLE="Change Record" HEADINGS_FILE="$TMP/nope.txt" PR_BODY_FILE="$FIX/body-valid.md" bash "$SCRIPT"
check "config: HEADINGS_FILE unreadable" 2 "cannot read HEADINGS_FILE"
printf '# only a comment\n\n' >"$TMP/empty-headings.txt"
capture env -i PATH="$PATH" SECTION_TITLE="Change Record" HEADINGS_FILE="$TMP/empty-headings.txt" PR_BODY_FILE="$FIX/body-valid.md" bash "$SCRIPT"
check "config: HEADINGS_FILE lists nothing" 2 "lists no headings"
capture env -i PATH="$PATH" SECTION_TITLE="Change Record" HEADINGS_FILE="$HEADINGS" ENUM_HEADING="Risk level" PR_BODY_FILE="$FIX/body-valid.md" bash "$SCRIPT"
check "config: ENUM_VALUES_FILE missing" 2 "ENUM_VALUES_FILE must be set"
capture env -i PATH="$PATH" SECTION_TITLE="Change Record" HEADINGS_FILE="$HEADINGS" ENUM_HEADING="Risk level" ENUM_VALUES_FILE="$TMP/nope.txt" PR_BODY_FILE="$FIX/body-valid.md" bash "$SCRIPT"
check "config: ENUM_VALUES_FILE unreadable" 2 "cannot read ENUM_VALUES_FILE"
capture env -i PATH="$PATH" SECTION_TITLE="Change Record" HEADINGS_FILE="$HEADINGS" ENUM_HEADING="Not a heading" ENUM_VALUES_FILE="$LEVELS" PR_BODY_FILE="$FIX/body-valid.md" bash "$SCRIPT"
check "config: ENUM_HEADING not in the headings file" 2 "is not in HEADINGS_FILE"
capture env -i PATH="$PATH" SECTION_TITLE="Change Record" HEADINGS_FILE="$HEADINGS" MAX_VALUE_LENGTH=abc PR_BODY_FILE="$FIX/body-valid.md" bash "$SCRIPT"
check "config: MAX_VALUE_LENGTH not a number" 2 "MAX_VALUE_LENGTH must be a whole number"
capture env -i PATH="$PATH" SECTION_TITLE="Change Record" HEADINGS_FILE="$HEADINGS" PR_BODY_FILE="$TMP/nope.md" bash "$SCRIPT"
check "config: PR_BODY_FILE unreadable" 2 "cannot read the pull request body"
printf 'not json' >"$TMP/event-broken.json"
capture env -i PATH="$PATH" SECTION_TITLE="Change Record" HEADINGS_FILE="$HEADINGS" GITHUB_EVENT_PATH="$TMP/event-broken.json" bash "$SCRIPT"
check "config: event file is not JSON" 2 "cannot read the pull request body"

finish
