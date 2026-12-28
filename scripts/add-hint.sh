#!/usr/bin/env bash
# add-hint.sh — inject a hint into a running (or any) Cairn project. Hints are
# absorbed by the agents on their next loop — steer a live run or hand it context.
# Usage:
#   scripts/add-hint.sh <project_id> "<text>"            # inline text
#   scripts/add-hint.sh <project_id> @report.md [creator]
# Server override: SERVER=http://host:8000 scripts/add-hint.sh ...
set -eu
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib.sh
. "$SCRIPT_DIR/lib.sh"

[ $# -ge 2 ] || { echo "Usage: scripts/add-hint.sh <project_id> \"<text>\"|@file [creator]" >&2; exit 2; }
post_hint "$1" "$2" "${3:-operator}" | python3 -m json.tool 2>/dev/null || true
