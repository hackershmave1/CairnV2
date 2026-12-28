#!/usr/bin/env bash
# launch-goal.sh — launch one filled goal as a Cairn project, optionally seeding the
# previous stage's report as a hint, and injecting creds at launch (never from the file).
# Usage: scripts/launch-goal.sh <campaign> <goal-number> [options]
#   --seed FILE | --seed-last | --creator NAME | --creds-file FILE | --server URL | --cap N
set -eu
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib.sh
. "$SCRIPT_DIR/lib.sh"

SEED=""; SEED_LAST=0; SEED_CREATOR="prior-stage"; SEED_CAP_V=8000; CREDS_FILE=""
POS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --seed) SEED="$2"; shift 2;;
    --seed-last) SEED_LAST=1; shift;;
    --creator) SEED_CREATOR="$2"; shift 2;;
    --creds-file) CREDS_FILE="$2"; shift 2;;
    --server) SERVER="$2"; shift 2;;
    --cap) SEED_CAP_V="$2"; shift 2;;
    -h|--help) sed -n '2,7p' "$0"; exit 0;;
    -*) echo "Unknown option: $1" >&2; exit 2;;
    *) POS+=("$1"); shift;;
  esac
done
[ "${#POS[@]}" -ge 2 ] || { echo "Usage: scripts/launch-goal.sh <campaign> <goal-number> [options]" >&2; exit 2; }
CAMP="${POS[0]}"; NUM="${POS[1]}"
require_deployment_root || exit 1

GOAL="$(resolve_goal "$CAMP" "$NUM" || true)"
[ -n "$GOAL" ] || { echo "ERROR: no goal matching '$NUM' in campaigns/$CAMP/goals/" >&2; exit 1; }

if [ "$SEED_LAST" = 1 ] && [ -z "$SEED" ]; then
  # shellcheck disable=SC2012  # REPORT-*.md names are controlled (no spaces); newest-by-mtime wanted
  SEED="$(ls -t campaigns/"$CAMP"/artifacts/REPORT-*.md 2>/dev/null | head -1 || true)"
  if [ -n "$SEED" ]; then echo "Seeding newest report: $SEED"; else echo "No REPORT-*.md in campaigns/$CAMP/artifacts/ — launching without a seed."; fi
fi
[ -z "$SEED" ] || [ -f "$SEED" ] || { echo "ERROR: seed file not found: $SEED" >&2; exit 1; }

CREDS_TEXT=""
if [ -n "$CREDS_FILE" ]; then
  [ -f "$CREDS_FILE" ] || { echo "ERROR: --creds-file not found: $CREDS_FILE" >&2; exit 1; }
  CREDS_TEXT="$(read_creds_file "$CREDS_FILE")"
fi

echo "Launching $(basename "$GOAL")${SEED:+  (+ seed: $(basename "$SEED"))}"
if pid="$(CREDS_TEXT="$CREDS_TEXT" SEED_FILE="$SEED" SEED_CREATOR="$SEED_CREATOR" SEED_CAP="$SEED_CAP_V" post_project "$GOAL")"; then
  echo "project $pid  —  watch at $SERVER"
else
  echo "launch failed" >&2; exit 1
fi
