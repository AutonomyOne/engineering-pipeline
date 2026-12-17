#!/usr/bin/env bash
# Validate a section of a pull request body. The body must contain a
# "## <SECTION_TITLE>" section with one bullet per required heading, written
# as "- **<Heading>:** <value>", each with a real, short value.
#
# Env:
#   SECTION_TITLE      title of the "## " section (required)
#   HEADINGS_FILE      file with one required heading per line; blank lines
#                      and lines starting with # are ignored (required)
#   ENUM_HEADING       a heading whose value, lower-cased, must be one of the
#                      values in ENUM_VALUES_FILE (optional)
#   ENUM_VALUES_FILE   same file format; required when ENUM_HEADING is set
#   MAX_VALUE_LENGTH   longest allowed value in characters (default: 180)
#   PR_BODY_FILE       file holding the pull request body; otherwise the body
#                      is read from the event file at GITHUB_EVENT_PATH; with
#                      neither set the check is skipped
#
# Exit codes: 0 valid or skipped, 1 invalid body, 2 missing or unreadable
# configuration.

set -euo pipefail

exec python3 - <<'PY'
from __future__ import annotations

import json
import os
import re
import sys
from pathlib import Path


def config_error(message: str) -> None:
    print(f"check-pr-body-section: {message}", file=sys.stderr)
    raise SystemExit(2)


def required_env(name: str) -> str:
    value = os.environ.get(name, "")
    if not value:
        config_error(f"{name} must be set")
    return value


def read_list(path_text: str, label: str) -> list[str]:
    try:
        text = Path(path_text).read_text(encoding="utf-8")
    except OSError as error:
        config_error(f"cannot read {label} {path_text}: {error.strerror}")
    return [
        line.strip()
        for line in text.splitlines()
        if line.strip() and not line.startswith("#")
    ]


title = required_env("SECTION_TITLE")
headings = read_list(required_env("HEADINGS_FILE"), "HEADINGS_FILE")
if not headings:
    config_error("HEADINGS_FILE lists no headings")

enum_heading = os.environ.get("ENUM_HEADING", "")
enum_values: set[str] = set()
if enum_heading:
    enum_values = set(
        read_list(required_env("ENUM_VALUES_FILE"), "ENUM_VALUES_FILE")
    )
    if enum_heading not in headings:
        config_error(f"ENUM_HEADING {enum_heading!r} is not in HEADINGS_FILE")

max_text = os.environ.get("MAX_VALUE_LENGTH") or "180"
try:
    max_length = int(max_text)
except ValueError:
    config_error(f"MAX_VALUE_LENGTH must be a whole number, got {max_text!r}")

body_file = os.environ.get("PR_BODY_FILE")
try:
    if body_file:
        body = Path(body_file).read_text(encoding="utf-8")
    else:
        event_path = os.environ.get("GITHUB_EVENT_PATH")
        if not event_path:
            print(
                "check-pr-body-section: skipped; PR_BODY_FILE/GITHUB_EVENT_PATH not set"
            )
            raise SystemExit(0)
        event = json.loads(Path(event_path).read_text(encoding="utf-8"))
        body = (event.get("pull_request") or {}).get("body") or ""
except (OSError, ValueError) as error:
    config_error(f"cannot read the pull request body: {error}")

section_match = re.search(
    rf"(?ims)^##\s+{re.escape(title)}\s*$\n(?P<body>.*?)(?=^##\s+|\Z)",
    body,
)
if not section_match:
    print(f"PR body is missing required section: ## {title}", file=sys.stderr)
    raise SystemExit(1)

section = section_match.group("body")
values: dict[str, str] = {}
for heading in headings:
    pattern = re.compile(
        rf"(?im)^\s*[-*]\s+\*\*{re.escape(heading)}:\*\*\s*(?P<value>.+?)\s*$"
    )
    match = pattern.search(section)
    if not match:
        print(f"{title} missing heading: {heading}", file=sys.stderr)
        raise SystemExit(1)
    value = match.group("value").strip()
    lowered = value.lower()
    if not value or "<" in value or ">" in value or lowered in {"tbd", "todo", "???"}:
        print(f"{title} heading needs a real short value: {heading}", file=sys.stderr)
        raise SystemExit(1)
    if len(value) > max_length:
        print(
            f"{title} value is too long ({heading}); keep it under {max_length} chars",
            file=sys.stderr,
        )
        raise SystemExit(1)
    values[heading] = value

if enum_heading:
    chosen = values[enum_heading].lower()
    if chosen not in enum_values:
        allowed = ", ".join(sorted(enum_values))
        print(
            f"Invalid {enum_heading.lower()}: {values[enum_heading]!r}. "
            f"Allowed: {allowed}",
            file=sys.stderr,
        )
        raise SystemExit(1)

print(f"{title} present and structurally valid")
PY
