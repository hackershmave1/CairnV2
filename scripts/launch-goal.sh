#!/usr/bin/env bash
#
# launch-goal.sh — launch one filled goal as a Cairn project, optionally seeding
# the previous stage's report in as a hint so the agents carry it forward.
#
# Each Cairn project is its own fact-graph, so a later goal starts blind to an
# earlier one. A Hint is how you bridge them: it is injected human context the
# agents absorb on their next loop. This seeds the prior report as that hint.
#
# Usage:
#   scripts/launch-goal.sh <campaign> <goal-number> [options]
#
#   <campaign>       campaign name under campaigns/
#   <goal-number>    e.g. 01  (matches campaigns/<campaign>/goals/01-*.json)
#
# Options:
#   --seed FILE      seed this report file as a hint (leads to verify)
#   --seed-last      seed the newest campaigns/<campaign>/artifacts/REPORT-*.md
#   --creator NAME   hint creator label (default: prior-stage)
#   --server URL     Cairn server (default: http://localhost:8000)
#   --cap N          max characters of the seed to include (default: 8000)
#
set -eu

SERVER="http://localhost:8000"; SEED=""; SEED_LAST=0; CREATOR="prior-stage"; CAP=8000
POS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --seed) SEED="$2"; shift 2;;
    --seed-last) SEED_LAST=1; shift;;
    --creator) CREATOR="$2"; shift 2;;
    --server) SERVER="$2"; shift 2;;
    --cap) CAP="$2"; shift 2;;
    -h|--help) sed -n '2,24p' "$0"; exit 0;;
    -*) echo "Unknown option: $1" >&2; exit 2;;
    *) POS+=("$1"); shift;;
  esac
done
[ "${#POS[@]}" -ge 2 ] || { echo "Usage: scripts/launch-goal.sh <campaign> <goal-number> [options]" >&2; exit 2; }
CAMP="${POS[0]}"; NUM="${POS[1]}"

GOAL="$(ls campaigns/"$CAMP"/goals/"$NUM"-*.json 2>/dev/null | head -1 || true)"
[ -n "$GOAL" ] && [ -f "$GOAL" ] || { echo "ERROR: no goal matching '$NUM' in campaigns/$CAMP/goals/" >&2; exit 1; }

if [ "$SEED_LAST" = 1 ] && [ -z "$SEED" ]; then
  SEED="$(ls -t campaigns/"$CAMP"/artifacts/REPORT-*.md 2>/dev/null | head -1 || true)"
  [ -n "$SEED" ] && echo "Seeding newest report: $SEED" || echo "No REPORT-*.md in campaigns/$CAMP/artifacts/ — launching without a seed."
fi
[ -z "$SEED" ] || [ -f "$SEED" ] || { echo "ERROR: seed file not found: $SEED" >&2; exit 1; }

# build the POST body: goal JSON + optional prior-report hint
BODY="$(GOAL="$GOAL" SEED="$SEED" CREATOR="$CREATOR" CAP="$CAP" python3 <<'PY'
import os, json
d = json.load(open(os.environ['GOAL'], encoding='utf-8'))
d.setdefault('hints', [])
seed = os.environ.get('SEED', '')
if seed:
    cap = int(os.environ['CAP'])
    t = open(seed, encoding='utf-8').read()
    if len(t) > cap:
        t = t[:cap] + "\n\n...[truncated — see the full report in artifacts/]"
    content = ("Context carried from the prior stage (" + os.path.basename(seed) +
               "). Treat these as leads to re-verify, not confirmed facts:\n\n" + t)
    d['hints'].append({'content': content, 'creator': os.environ['CREATOR']})
print(json.dumps(d))
PY
)"

echo "Launching $(basename "$GOAL")${SEED:+  (+ seed: $(basename "$SEED"))}"
printf '%s' "$BODY" | curl -sS -X POST "$SERVER/projects" \
  -H 'Content-Type: application/json' --data @- | python3 -m json.tool
