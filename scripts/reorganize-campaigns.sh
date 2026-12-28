#!/usr/bin/env bash
# reorganize-campaigns.sh — one-time ORGANIZE of a deployment's scattered campaign
# data into campaigns/<name>/{goals,artifacts,evidence,monitor}, plus a reusable
# campaigns/_TEMPLATE skeleton. Safe + idempotent: relocates only (no deletes; an
# emptied artifacts/ dir is rmdir'd), and keeps run data out of git.
# Usage: scripts/reorganize-campaigns.sh [campaign-name]   (default: causematch)
set -eu
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib.sh
. "$SCRIPT_DIR/lib.sh"

CAMP_NAME="${1:-causematch}"
CAMP="campaigns/${CAMP_NAME}"
require_deployment_root || exit 1
mkdir -p "$CAMP"

# goals
if [ -d causematch_goals ] && [ ! -e "$CAMP/goals" ]; then mv causematch_goals "$CAMP/goals"; fi
# evidence
if [ -d evidence ] && [ ! -e "$CAMP/evidence" ]; then mv evidence "$CAMP/evidence"; fi
# monitor run logs (the cairn-monitor.sh tool stays at the repo root)
mkdir -p "$CAMP/monitor"
for m in cairn-monitor-*/ ; do [ -d "$m" ] && mv "$m" "$CAMP/monitor/"; done
# worker artifacts: top-level per-project dirs are canonical
mkdir -p "$CAMP/artifacts"
for p in artifacts/cairn-dispatch-proj_* ; do [ -d "$p" ] && mv "$p" "$CAMP/artifacts/"; done
# nested duplicate copy -> moved aside, kept for you to verify then remove
if [ -d artifacts/causematch_artifacts ] && [ ! -e "$CAMP/_artifacts_DUPLICATE_review_then_delete" ]; then
  mv artifacts/causematch_artifacts "$CAMP/_artifacts_DUPLICATE_review_then_delete"
fi
rmdir artifacts 2>/dev/null || true

# reusable skeleton so every future campaign has the same shape
mkdir -p campaigns/_TEMPLATE/goals campaigns/_TEMPLATE/artifacts campaigns/_TEMPLATE/evidence campaigns/_TEMPLATE/monitor
find campaigns/_TEMPLATE -type d -empty -exec sh -c 'touch "$1/.gitkeep"' _ {} \;

ensure_campaigns_gitignored

echo "=== new layout ==="
find campaigns -maxdepth 2 -type d | sort

cat <<'EOF'

Next:
  1. Verify the duplicate, then delete it:
       diff -rq campaigns/*/artifacts campaigns/*/_artifacts_DUPLICATE_review_then_delete
       # if identical: rm -rf campaigns/*/_artifacts_DUPLICATE_review_then_delete
  2. Run data is kept out of git ('campaigns/' is in .gitignore, added above if missing).
EOF
