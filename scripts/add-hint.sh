#!/usr/bin/env bash
#
# add-hint.sh — inject a hint into a running (or any) Cairn project.
# Hints are absorbed by the agents on their next OODA loop — use them to steer
# a live run or to hand a project context it didn't start with.
#
# Usage:
#   scripts/add-hint.sh <project_id> "<text>"        # inline text
#   scripts/add-hint.sh <project_id> @report.md      # read text from a file
#   scripts/add-hint.sh <project_id> @report.md operator   # optional creator label
#
# Server override:  SERVER=http://host:8000 scripts/add-hint.sh ...
#
set -eu
SERVER="${SERVER:-http://localhost:8000}"
[ $# -ge 2 ] || { echo "Usage: scripts/add-hint.sh <project_id> \"<text>\"|@file [creator]" >&2; exit 2; }
PID="$1"; SRC="$2"; CREATOR="${3:-operator}"

BODY="$(SRC="$SRC" CREATOR="$CREATOR" python3 <<'PY'
import os, json
src = os.environ['SRC']
content = open(src[1:], encoding='utf-8').read() if src.startswith('@') else src
content = content.strip()
assert content, "hint content is empty"
print(json.dumps({"content": content, "creator": os.environ['CREATOR']}))
PY
)"
printf '%s' "$BODY" | curl -sS -X POST "$SERVER/projects/$PID/hints" \
  -H 'Content-Type: application/json' --data @- | python3 -m json.tool
