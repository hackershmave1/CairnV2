#!/usr/bin/env bash
#
# setup-campaign.sh — guided wrapper to stand up a Cairn campaign end to end.
#
# Run with no arguments for an interactive wizard that walks every option:
#   target -> goals -> login details -> scope/collector -> backend -> launch.
# Or drive it non-interactively with flags (see below).
#
# It:
#   1. Fills your target/scope/auth into every goal template in goals/ and writes
#      the filled copies to campaigns/<name>/goals/.
#   2. Confirms the OpenRouter backend configured in dispatch.yaml.
#   3. Brings the Docker stack up (if needed) and POSTs the goals you chose.
#
# Run from the deployment root (dispatch.yaml + docker-compose.yaml present).
#
# Flags (skip the wizard for any you pass):
#   --name NAME  --target URL  --scope TEXT  --auth TEXT  --creds TEXT
#   --collector HOST  --server URL  --launch "all|none|00 02 04"  --yes
#
set -eu

NAME=""; TARGET=""; SCOPE=""; AUTH=""; CREDS=""; COLLECTOR=""
SERVER="http://localhost:8000"; LAUNCH=""; ASSUME_YES=0; CREDS_SET=0

while [ $# -gt 0 ]; do
  case "$1" in
    --name) NAME="$2"; shift 2;;
    --target) TARGET="$2"; shift 2;;
    --scope) SCOPE="$2"; shift 2;;
    --auth) AUTH="$2"; shift 2;;
    --creds) CREDS="$2"; CREDS_SET=1; shift 2;;
    --collector) COLLECTOR="$2"; shift 2;;
    --server) SERVER="$2"; shift 2;;
    --launch) LAUNCH="$2"; shift 2;;
    --yes) ASSUME_YES=1; shift;;
    -h|--help) sed -n '2,20p' "$0"; exit 0;;
    *) echo "Unknown option: $1" >&2; exit 2;;
  esac
done

# ---- preflight ------------------------------------------------------------
if [ ! -f docker-compose.yaml ] || [ ! -f dispatch.yaml ]; then
  echo "ERROR: run from the Cairn deployment root (dispatch.yaml / docker-compose.yaml not found)." >&2; exit 1
fi
[ -d goals ] || { echo "ERROR: goals/ not found — pull the template library first." >&2; exit 1; }

on_tty=0; [ -t 0 ] && on_tty=1
ask() { # ask "prompt" "default" -> echoes the answer (default if empty)
  local p="$1" d="${2:-}" a=""
  if [ -n "$d" ]; then printf '%s [%s]: ' "$p" "$d" >/dev/tty; else printf '%s: ' "$p" >/dev/tty; fi
  read -r a </dev/tty || a=""
  [ -n "$a" ] && echo "$a" || echo "$d"
}
confirm() { # confirm "q" -> 0 for yes
  [ "$ASSUME_YES" = 1 ] && return 0
  printf '%s [y/N] ' "$1" >/dev/tty; local a=""; read -r a </dev/tty || a=""
  case "$a" in y|Y|yes|YES) return 0;; *) return 1;; esac
}

# list goals as "<num>\t<label>"
goals_list() {
  for t in goals/[0-9][0-9]-*.json; do
    [ -f "$t" ] || continue
    b="$(basename "$t" .json)"; num="${b%%-*}"; lbl="$(echo "${b#*-}" | tr '-' ' ')"
    printf '%s\t%s\n' "$num" "$lbl"
  done
}

# ======================================================================
# WIZARD  (runs when interactive and --target was not supplied)
# ======================================================================
if [ -z "$TARGET" ] && [ "$on_tty" = 1 ]; then
  echo "=== Cairn campaign setup ==="

  # a) target
  while [ -z "$TARGET" ]; do TARGET="$(ask 'a) Target URL (https://...)' '')"; done

  # name (defaults to the target host)
  host="$(echo "$TARGET" | sed -E 's#^[a-z]+://##; s#/.*$##; s#[^A-Za-z0-9._-]#_#g')"
  NAME="$(ask 'Campaign name' "$host")"

  # b) which goals
  echo "b) Which goals? (each becomes its own Cairn project)"
  goals_list | while IFS="$(printf '\t')" read -r n l; do printf '    %s  %s\n' "$n" "$l"; done
  sel="$(ask 'Pick numbers (e.g. 00 02 04), or all' 'all')"
  sel="$(printf '%s' "$sel" | tr -d "\"'" | tr ',' ' ')"
  LAUNCH="$sel"

  # c) login details
  echo "c) Login details for the test environment:"
  echo "    1) username + password"
  echo "    2) n/a (test unauthenticated)"
  choice="$(ask 'Choose 1 or 2' '2')"
  if [ "$choice" = "1" ]; then
    uname="$(ask '   username' '')"
    printf '   password: ' >/dev/tty; read -rs pw </dev/tty || pw=""; echo >/dev/tty
    loginpath="$(ask '   login path/URL (optional, e.g. /login)' '')"
    if [ -n "$loginpath" ]; then AUTH="log in at $loginpath using the username and password below"
    else AUTH="log in via the application's standard login flow using the username and password below"; fi
    CREDS="username: ${uname}, password: ${pw}"; CREDS_SET=1
    echo "   (creds will be written into the gitignored campaign JSON and the Cairn graph/logs — rotate after the run)" >/dev/tty
  fi

  # d) other options
  echo "d) Other options (Enter to accept defaults):"
  SCOPE="$(ask '   Scope' "$TARGET and its same-origin API only")"
  case " $LAUNCH " in *" 05 "*|" all ")
    COLLECTOR="$(ask '   OOB collector for blind SSRF (05), blank to skip' '')";; esac
fi

# ---- defaults for anything still unset -----------------------------------
[ -n "$TARGET" ] || { echo "ERROR: --target is required (non-interactive)." >&2; exit 2; }
host="$(echo "$TARGET" | sed -E 's#^[a-z]+://##; s#/.*$##; s#[^A-Za-z0-9._-]#_#g')"
[ -n "$NAME" ]      || NAME="$host"
[ -n "$SCOPE" ]     || SCOPE="$TARGET and its same-origin API only"
[ -n "$AUTH" ]      || AUTH="no credentials provided (test unauthenticated)"
[ "$CREDS_SET" = 1 ] || CREDS="none (unauthenticated assessment)"
[ -n "$COLLECTOR" ] || COLLECTOR="(not configured — pass --collector to enable blind-SSRF confirmation)"
[ -n "$LAUNCH" ]    || { [ "$ASSUME_YES" = 1 ] && LAUNCH="all" || LAUNCH="ask"; }

# ---- confirm the OpenRouter backend --------------------------------------
echo; echo "== Backend =="
if grep -q 'openrouter.ai' dispatch.yaml; then
  MODEL="$(grep -E '^[[:space:]]*PI_MODEL:' dispatch.yaml | head -1 | sed -E 's/.*PI_MODEL:[[:space:]]*"?([^"#]+)"?.*/\1/' | tr -d ' ')"
  echo "dispatch.yaml uses OpenRouter via the pi worker; model: ${MODEL:-<unset>}"
  grep -qE '^[[:space:]]*PI_API_KEY:[[:space:]]*"?sk-or-' dispatch.yaml || \
    echo "WARNING: no sk-or- key detected — the run will fail auth until you set one." >&2
  confirm "Use OpenRouter (model ${MODEL:-unknown})?" || { echo "Aborted."; exit 1; }
else
  echo "dispatch.yaml does NOT reference openrouter.ai." >&2
  echo "Copy your OpenRouter template in and add your key:  cp dispatch.openrouter.yaml dispatch.yaml" >&2
  exit 1
fi

# ---- fill goals -----------------------------------------------------------
DEST="campaigns/${NAME}/goals"; mkdir -p "$DEST"
# enforce (don't just assume) that run data holding creds can't be committed
if ! { [ -f .gitignore ] && grep -qxF 'campaigns/' .gitignore; }; then
  printf 'campaigns/\n' >> .gitignore
  echo "Added 'campaigns/' to .gitignore (filled campaigns hold creds — keep them local)."
fi
echo; echo "== Filling goals -> $DEST =="
for t in goals/[0-9][0-9]-*.json; do
  [ -f "$t" ] || continue
  base="$(basename "$t" .json)"; out="$DEST/$base.json"
  TARGET_ORIGIN="$TARGET" SCOPE="$SCOPE" AUTH_METHOD="$AUTH" TEST_CREDENTIALS="$CREDS" \
  REPORT_PATH="/home/kali/workspace/REPORT-$base.md" COLLECTOR="$COLLECTOR" \
  python3 - "$t" "$out" <<'PY'
import os, sys, json
src, dst = sys.argv[1], sys.argv[2]
repl = {'<TARGET_ORIGIN>':os.environ['TARGET_ORIGIN'],'<SCOPE>':os.environ['SCOPE'],
        '<AUTH_METHOD>':os.environ['AUTH_METHOD'],'<TEST_CREDENTIALS>':os.environ['TEST_CREDENTIALS'],
        '<REPORT_PATH>':os.environ['REPORT_PATH'],'<COLLECTOR>':os.environ['COLLECTOR']}
s = open(src, encoding='utf-8').read()
for k, v in repl.items():
    s = s.replace(k, json.dumps(v)[1:-1])  # JSON-escape: quotes/backslashes/newlines in values stay valid
d = json.loads(s)  # fail loudly if substitution broke the JSON
json.dump(d, open(dst, 'w', encoding='utf-8'), ensure_ascii=False)
PY
  echo "  filled $base"
done
echo "All goals filled for: $TARGET"

# ---- resolve launch set ---------------------------------------------------
if [ "$LAUNCH" = "ask" ]; then
  echo; echo "Filled goals:"; ls -1 "$DEST" | sed 's/^/  /'
  printf 'Launch which? [all / none / 00 02 04] (default: none) ' >/dev/tty
  read -r LAUNCH </dev/tty || LAUNCH=""; [ -n "$LAUNCH" ] || LAUNCH="none"
fi
# tolerate quotes/commas pasted into any selection (flag or interactive)
LAUNCH="$(printf '%s' "$LAUNCH" | tr -d "\"'" | tr ',' ' ')"
case "$LAUNCH" in
  none|NONE) echo; echo "Filled only — launch later with:";
             echo "  curl -X POST $SERVER/projects -H 'Content-Type: application/json' --data @$DEST/<goal>.json"; exit 0;;
esac

# ---- bring the stack up ---------------------------------------------------
echo; echo "== Docker stack =="
if ! docker compose ps --status running 2>/dev/null | grep -q cairn-server; then
  confirm "Stack not running. Start it (docker compose up -d --build)?" || { echo "Not started; nothing launched."; exit 0; }
  docker compose up -d --build
else echo "cairn-server already running."; fi
printf "Waiting for %s/projects " "$SERVER"
for _ in $(seq 1 30); do curl -fs "$SERVER/projects" >/dev/null 2>&1 && { echo "— up."; break; }; printf "."; sleep 2; done
curl -fs "$SERVER/projects" >/dev/null 2>&1 || { echo; echo "ERROR: server not reachable at $SERVER" >&2; exit 1; }

echo "Reminder: confirm your OpenRouter credit cap AND workspace guardrail are raised before a big run."

# ---- launch ---------------------------------------------------------------
launch_one() {
  f="$1"; [ -f "$f" ] || { echo "  skip (missing): $f"; return; }
  resp="$(curl -fsS -X POST "$SERVER/projects" -H 'Content-Type: application/json' --data @"$f")" || { echo "  FAILED: $(basename "$f")"; return; }
  pid="$(printf '%s' "$resp" | python3 -c 'import sys,json
try:
 d=json.load(sys.stdin); print(d.get("id") or d.get("project",{}).get("id") or "?")
except Exception: print("?")')"
  echo "  launched $(basename "$f") -> project $pid"
}
echo; echo "== Launch =="
if [ "$LAUNCH" = "all" ] || [ "$LAUNCH" = "ALL" ]; then
  for f in "$DEST"/[0-9][0-9]-*.json; do launch_one "$f"; done
else
  for n in $LAUNCH; do
    m="$(ls "$DEST"/${n}-*.json 2>/dev/null | head -1 || true)"
    [ -n "$m" ] && launch_one "$m" || echo "  no goal matching '$n'"
  done
fi
echo; echo "Watch: $SERVER   Reports: each worker /home/kali/workspace/REPORT-<goal>.md"
echo "Copy out:  docker cp <worker-id>:/home/kali/workspace/. campaigns/${NAME}/artifacts/"
