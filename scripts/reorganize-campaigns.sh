#!/usr/bin/env bash
#
# reorganize-campaigns.sh
#
# One-time cleanup that rearranges a Cairn *deployment* directory's scattered
# campaign data into a consistent per-campaign layout:
#
#   campaigns/<name>/
#     goals/      campaign JSON files
#     artifacts/  per-project worker output (cairn-dispatch-proj_*)
#     evidence/   curated evidence output
#     monitor/    cairn-monitor-*/ egress-log runs
#   campaigns/_TEMPLATE/{goals,artifacts,evidence,monitor}/   (copy for new campaigns)
#
# Safe + idempotent: it only *relocates* files (never deletes), guards every move
# with an existence check, and refuses to run anywhere but a deployment root.
# A duplicate artifacts copy is moved aside (not deleted) for you to verify.
#
# Live deployment files (dispatch.yaml, docker-compose.yaml, Dockerfile*, cairn/,
# datas/, container/, docs/, cairn-monitor.sh) are left untouched.
#
# Usage:
#   scripts/reorganize-campaigns.sh [campaign-name]      # default: causematch
#
set -eu

CAMP_NAME="${1:-causematch}"
CAMP="campaigns/${CAMP_NAME}"

if [ ! -f docker-compose.yaml ] || [ ! -f dispatch.yaml ]; then
  echo "Refusing: run from the Cairn deployment root (dispatch.yaml / docker-compose.yaml not found here)." >&2
  exit 1
fi

mkdir -p "$CAMP"

# goals
if [ -d causematch_goals ] && [ ! -e "$CAMP/goals" ]; then
  mv causematch_goals "$CAMP/goals"
fi

# evidence
if [ -d evidence ] && [ ! -e "$CAMP/evidence" ]; then
  mv evidence "$CAMP/evidence"
fi

# monitor run logs (the cairn-monitor.sh tool stays at the repo root)
mkdir -p "$CAMP/monitor"
for m in cairn-monitor-*/ ; do
  [ -d "$m" ] && mv "$m" "$CAMP/monitor/"
done

# worker artifacts: top-level per-project dirs are canonical
mkdir -p "$CAMP/artifacts"
for p in artifacts/cairn-dispatch-proj_* ; do
  [ -d "$p" ] && mv "$p" "$CAMP/artifacts/"
done
# nested duplicate copy -> moved aside, kept for you to verify then remove
if [ -d artifacts/causematch_artifacts ] && [ ! -e "$CAMP/_artifacts_DUPLICATE_review_then_delete" ]; then
  mv artifacts/causematch_artifacts "$CAMP/_artifacts_DUPLICATE_review_then_delete"
fi
rmdir artifacts 2>/dev/null || true

# reusable skeleton so every future campaign has the same shape
mkdir -p campaigns/_TEMPLATE/{goals,artifacts,evidence,monitor}
find campaigns/_TEMPLATE -type d -empty -exec sh -c 'touch "$1/.gitkeep"' _ {} \;

# enforce that relocated run data (which can hold creds) stays out of git
if ! { [ -f .gitignore ] && grep -qxF 'campaigns/' .gitignore; }; then
  printf 'campaigns/\n' >> .gitignore
  echo "Added 'campaigns/' to .gitignore."
fi

echo "=== new layout ==="
find campaigns -maxdepth 2 -type d | sort

cat <<'EOF'

Next:
  1. Verify the duplicate, then delete it:
       diff -rq campaigns/*/artifacts campaigns/*/_artifacts_DUPLICATE_review_then_delete
       # if identical: rm -rf campaigns/*/_artifacts_DUPLICATE_review_then_delete
  2. Run data is kept out of git: 'campaigns/' is in .gitignore (added above if missing).
EOF
