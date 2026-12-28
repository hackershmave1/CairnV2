#!/usr/bin/env bash
#
# setup-campaign.sh — wrapper to stand up a Cairn campaign end to end.
#
#   1. Fills your target (and scope/auth/collector) into every goal template in
#      goals/ and writes the filled copies to campaigns/<name>/goals/.
#   2. Confirms the OpenRouter backend configured in dispatch.yaml.
#   3. Brings the Docker stack up (if it isn't already) and POSTs the campaigns
#      you choose to the Cairn server as projects.
#
# Run from the deployment root (where dispatch.yaml + docker-compose.yaml live).
#
# Usage:
#   scripts/setup-campaign.sh --name <campaign> --target <https://host> [options]
#
# Options:
#   --name NAME            campaign name  -> campaigns/NAME/goals/        (required)
#   --target URL           target origin, fills <TARGET_ORIGIN>          (required)
#   --scope TEXT           in-scope statement        (default: "<target> and its same-origin API only")
#   --auth TEXT            how to authenticate       (default: unauthenticated)
#   --creds TEXT           test credentials          (default: none)
#   --collector HOST       OOB collector for blind SSRF (default: unset -> 05-ssrf returns negative)
#   --server URL           Cairn server              (default: http://localhost:8000)
#   --launch SPEC          all | none | "00 02 04"   (default: ask)
#   --yes                  non-interactive: assume yes, --launch defaults to all
#
set -eu

# ---- defaults -------------------------------------------------------------
NAME=""; TARGET=""; SCOPE=""; AUTH=""; CREDS=""; COLLECTOR=""
SERVER="http://localhost:8000"; LAUNCH=""; ASSUME_YES=0

while [ $# -gt 0 ]; do
  case "$1" in
    --name)      NAME="$2"; shift 2;;
    --target)    TARGET="$2"; shift 2;;
    --scope)     SCOPE="$2"; shift 2;;
    --auth)      AUTH="$2"; shift 2;;
    --creds)     CREDS="$2"; shift 2;;
    --collector) COLLECTOR="$2"; shift 2;;
    --server)    SERVER="$2"; shift 2;;
    --launch)    LAUNCH="$2"; shift 2;;
    --yes)       ASSUME_YES=1; shift;;
    -h|--help)   sed -n '2,30p' "$0"; exit 0;;
    *) echo "Unknown option: $1" >&2; exit 2;;
  esac
done

# ---- preflight ------------------------------------------------------------
[ -n "$NAME" ]   || { echo "ERROR: --name is required" >&2; exit 2; }
[ -n "$TARGET" ] || { echo "ERROR: --target is required" >&2; exit 2; }
if [ ! -f docker-compose.yaml ] || [ ! -f dispatch.yaml ]; then
  echo "ERROR: run from the Cairn deployment root (dispatch.yaml / docker-compose.yaml not found)." >&2; exit 1
fi
[ -d goals ] || { echo "ERROR: goals/ not found — pull the template library first." >&2; exit 1; }

# fill defaults that depend on TARGET
[ -n "$SCOPE" ]     || SCOPE="$TARGET and its same-origin API only"
[ -n "$AUTH" ]      || AUTH="no credentials provided (test unauthenticated)"
[ -n "$CREDS" ]     || CREDS="none (unauthenticated assessment)"
[ -n "$COLLECTOR" ] || COLLECTOR="(not configured — pass --collector to enable blind-SSRF confirmation)"

confirm() { # confirm "question" -> returns 0 for yes
  [ "$ASSUME_YES" = 1 ] && return 0
  printf '%s [y/N] ' "$1"; read -r a </dev/tty || a=""
  case "$a" in y|Y|yes|YES) return 0;; *) return 1;; esac
}

# ---- 1. confirm the OpenRouter backend -----------------------------------
echo "== Backend =="
if grep -q 'openrouter.ai' dispatch.yaml; then
  MODEL="$(grep -E '^[[:space:]]*PI_MODEL:' dispatch.yaml | head -1 | sed -E 's/.*PI_MODEL:[[:space:]]*"?([^"#]+)"?.*/\1/' | tr -d ' ')"
  echo "dispatch.yaml uses OpenRouter via the pi worker; model: ${MODEL:-<unset>}"
  if ! grep -qE '^[[:space:]]*PI_API_KEY:[[:space:]]*"?sk-or-' dispatch.yaml; then
    echo "WARNING: no sk-or- key detected in dispatch.yaml — the run will fail auth until you set one." >&2
  fi
  confirm "Use OpenRouter (model ${MODEL:-unknown}) for this campaign?" || { echo "Aborted — edit dispatch.yaml to change the backend."; exit 1; }
else
  echo "dispatch.yaml does NOT reference openrouter.ai." >&2
  echo "Tip: your OpenRouter template is dispatch.openrouter.yaml — copy it in and add your key:" >&2
  echo "     cp dispatch.openrouter.yaml dispatch.yaml   # then edit PI_API_KEY" >&2
  exit 1
fi

# ---- 2. fill the goal templates ------------------------------------------
DEST="campaigns/${NAME}/goals"
mkdir -p "$DEST"
echo
echo "== Filling goals -> $DEST =="
count=0
for t in goals/[0-9][0-9]-*.json; do
  [ -f "$t" ] || continue
  base="$(basename "$t" .json)"
  out="$DEST/$base.json"
  TARGET_ORIGIN="$TARGET" SCOPE="$SCOPE" AUTH_METHOD="$AUTH" TEST_CREDENTIALS="$CREDS" \
  REPORT_PATH="/home/kali/workspace/REPORT-$base.md" COLLECTOR="$COLLECTOR" \
  python3 - "$t" "$out" <<'PY'
import os, sys, json
src, dst = sys.argv[1], sys.argv[2]
repl = {
    '<TARGET_ORIGIN>':   os.environ['TARGET_ORIGIN'],
    '<SCOPE>':           os.environ['SCOPE'],
    '<AUTH_METHOD>':     os.environ['AUTH_METHOD'],
    '<TEST_CREDENTIALS>':os.environ['TEST_CREDENTIALS'],
    '<REPORT_PATH>':     os.environ['REPORT_PATH'],
    '<COLLECTOR>':       os.environ['COLLECTOR'],
}
s = open(src, encoding='utf-8').read()
for k, v in repl.items():
    s = s.replace(k, v)
json.loads(s)  # fail loudly if substitution broke the JSON
open(dst, 'w', encoding='utf-8').write(s)
PY
  echo "  filled $base"
  count=$((count+1))
done
echo "Filled $count goals for target: $TARGET"
echo "(run data stays local — make sure .gitignore contains 'campaigns/')"

# ---- 3. bring the stack up -----------------------------------------------
echo
echo "== Docker stack =="
if ! docker compose ps --status running 2>/dev/null | grep -q cairn-server; then
  if confirm "Cairn stack is not running. Start it now (docker compose up -d --build)?"; then
    docker compose up -d --build
  else
    echo "Not starting the stack; nothing will be launched."; exit 0
  fi
else
  echo "cairn-server already running."
fi

# wait for the server to answer
printf "Waiting for %s/projects " "$SERVER"
for _ in $(seq 1 30); do
  if curl -fs "$SERVER/projects" >/dev/null 2>&1; then echo "— up."; break; fi
  printf "."; sleep 2
done
curl -fs "$SERVER/projects" >/dev/null 2>&1 || { echo; echo "ERROR: server not reachable at $SERVER" >&2; exit 1; }

# ---- 4. choose and launch -------------------------------------------------
echo
echo "== Launch =="
echo "Filled goals available to launch:"
ls -1 "$DEST" | sed 's/^/  /'
echo "Reminder: each goal becomes its own Cairn project (its own worker). A flash model is cheap,"
echo "but confirm your OpenRouter credit cap AND the workspace guardrail are raised before a big run."

if [ -z "$LAUNCH" ]; then
  if [ "$ASSUME_YES" = 1 ]; then
    LAUNCH="all"
  else
    printf 'Launch which? [all / none / space-separated numbers like "00 02 04"] (default: none) '
    read -r LAUNCH </dev/tty || LAUNCH=""
    [ -n "$LAUNCH" ] || LAUNCH="none"
  fi
fi

case "$LAUNCH" in
  none|NONE|"") echo "Filled only — nothing launched. Launch later with:";
                echo "  curl -X POST $SERVER/projects -H 'Content-Type: application/json' --data @$DEST/<goal>.json";
                exit 0;;
esac

launch_one() {
  f="$1"; [ -f "$f" ] || { echo "  skip (missing): $f"; return; }
  resp="$(curl -fsS -X POST "$SERVER/projects" -H 'Content-Type: application/json' --data @"$f")" || { echo "  FAILED: $f"; return; }
  pid="$(printf '%s' "$resp" | python3 -c 'import sys,json;
try:
    d=json.load(sys.stdin); print(d.get("id") or d.get("project",{}).get("id") or "?")
except Exception: print("?")')"
  echo "  launched $(basename "$f")  -> project $pid"
}

if [ "$LAUNCH" = "all" ] || [ "$LAUNCH" = "ALL" ]; then
  for f in "$DEST"/[0-9][0-9]-*.json; do launch_one "$f"; done
else
  for n in $LAUNCH; do
    match="$(ls "$DEST"/${n}-*.json 2>/dev/null | head -1 || true)"
    [ -n "$match" ] && launch_one "$match" || echo "  no goal matching '$n'"
  done
fi

echo
echo "Done. Watch the graph at $SERVER  |  follow a worker: docker logs -f \$(docker ps --filter name=cairn-worker -q | tail -1)"
echo "Reports land in each worker at /home/kali/workspace/REPORT-<goal>.md — copy out with:"
echo "  docker cp <worker-id>:/home/kali/workspace/. campaigns/${NAME}/artifacts/"
