#!/usr/bin/env bash
# setup-campaign.sh — guided wrapper to stand up a Cairn campaign.
#   1. Fills your target/scope/auth into every goal template -> campaigns/<name>/goals/
#      (credentials-free: creds are injected only at launch, never written to a file).
#   2. Confirms the OpenRouter backend in dispatch.yaml.
#   3. Brings the Docker stack up and POSTs the goals you choose.
# Run from the deployment root. Flags:
#   --name --target --scope --auth --collector --creds-file --server --launch "all|none|00 02" --yes
# Credentials: interactive paste (test creds) or --creds-file (gitignored username=/password= file).
set -eu
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib.sh
. "$SCRIPT_DIR/lib.sh"

NAME=""; TARGET=""; SCOPE=""; AUTH=""; COLLECTOR=""; CREDS_FILE=""; LAUNCH=""; ASSUME_YES=0
CREDS_TEXT=""   # in memory only — never written to a campaign file (ADR 0002)

while [ $# -gt 0 ]; do
  case "$1" in
    --name) NAME="$2"; shift 2;;
    --target) TARGET="$2"; shift 2;;
    --scope) SCOPE="$2"; shift 2;;
    --auth) AUTH="$2"; shift 2;;
    --collector) COLLECTOR="$2"; shift 2;;
    --creds-file) CREDS_FILE="$2"; shift 2;;
    --server) SERVER="$2"; shift 2;;
    --launch) LAUNCH="$2"; shift 2;;
    --yes) ASSUME_YES=1; shift;;
    -h|--help) sed -n '2,12p' "$0"; exit 0;;
    *) echo "Unknown option: $1" >&2; exit 2;;
  esac
done

require_deployment_root || exit 1
[ -d goals ] || { echo "ERROR: goals/ not found — pull the template library first." >&2; exit 1; }

on_tty=0; [ -t 0 ] && on_tty=1
if [ -n "$CREDS_FILE" ]; then
  [ -f "$CREDS_FILE" ] || { echo "ERROR: --creds-file not found: $CREDS_FILE" >&2; exit 1; }
  CREDS_TEXT="$(read_creds_file "$CREDS_FILE")"
fi

# ---- wizard (interactive, when no --target) -------------------------------
if [ -z "$TARGET" ] && [ "$on_tty" = 1 ]; then
  echo "=== Cairn campaign setup ==="
  while [ -z "$TARGET" ]; do TARGET="$(ask 'a) Target URL (https://...)' '')"; done
  host="$(printf '%s' "$TARGET" | sed -E 's#^[a-z]+://##; s#/.*$##; s#[^A-Za-z0-9._-]#_#g')"
  NAME="$(ask 'Campaign name' "$host")"
  echo "b) Which goals? (each becomes its own Cairn project)"
  for t in goals/[0-9][0-9]-*.json; do
    [ -f "$t" ] || continue
    b="$(basename "$t" .json)"; printf '    %s  %s\n' "${b%%-*}" "$(printf '%s' "${b#*-}" | tr '-' ' ')"
  done
  LAUNCH="$(normalize_selection "$(ask 'Pick numbers (e.g. 00 02 04), or all' 'all')")"
  if [ -z "$CREDS_TEXT" ]; then
    echo "c) Login details for the test environment:"
    echo "    1) paste username + password"
    echo "    2) n/a (test unauthenticated)"
    if [ "$(ask 'Choose 1 or 2' '2')" = "1" ]; then
      uname="$(ask '   username' '')"
      printf '   password: ' >/dev/tty; read -rs pw </dev/tty || pw=""; echo >/dev/tty
      loginpath="$(ask '   login path/URL (optional, e.g. /login)' '')"
      if [ -n "$loginpath" ]; then AUTH="log in at $loginpath using the provided test credentials"
      else AUTH="log in using the provided test credentials via the standard login flow"; fi
      CREDS_TEXT="username: ${uname}, password: ${pw}"
      echo "   (creds kept in memory, sent only in the launch request — not written to any file)" >/dev/tty
    fi
  fi
  echo "d) Other options (Enter to accept defaults):"
  SCOPE="$(ask '   Scope' "$TARGET and its same-origin API only")"
  case " $LAUNCH " in *" 05 "*|" all ") COLLECTOR="$(ask '   OOB collector for blind SSRF (05), blank to skip' '')";; esac
fi

# ---- defaults -------------------------------------------------------------
[ -n "$TARGET" ] || { echo "ERROR: --target is required (non-interactive)." >&2; exit 2; }
host="$(printf '%s' "$TARGET" | sed -E 's#^[a-z]+://##; s#/.*$##; s#[^A-Za-z0-9._-]#_#g')"
[ -n "$NAME" ] || NAME="$host"
[ -n "$SCOPE" ] || SCOPE="$TARGET and its same-origin API only"
if [ -n "$CREDS_TEXT" ]; then
  [ -n "$AUTH" ] || AUTH="log in using the provided test credentials via the standard login flow"
else
  [ -n "$AUTH" ] || AUTH="no credentials provided (test unauthenticated)"
fi
[ -n "$COLLECTOR" ] || COLLECTOR="(not configured — pass --collector to enable blind-SSRF confirmation)"
[ -n "$LAUNCH" ] || { if [ "$ASSUME_YES" = 1 ]; then LAUNCH="all"; else LAUNCH="ask"; fi; }
LAUNCH="$(normalize_selection "$LAUNCH")"

# ---- confirm OpenRouter backend ------------------------------------------
echo; echo "== Backend =="
if grep -q 'openrouter.ai' dispatch.yaml; then
  MODEL="$(grep -E '^[[:space:]]*PI_MODEL:' dispatch.yaml | head -1 | sed -E 's/.*PI_MODEL:[[:space:]]*"?([^"#]+)"?.*/\1/' | tr -d ' ')"
  echo "dispatch.yaml uses OpenRouter via the pi worker; model: ${MODEL:-<unset>}"
  grep -qE '^[[:space:]]*PI_API_KEY:[[:space:]]*"?sk-or-' dispatch.yaml || echo "WARNING: no sk-or- key detected — the run will fail auth until you set one." >&2
  confirm "Use OpenRouter (model ${MODEL:-unknown})?" || { echo "Aborted."; exit 1; }
else
  echo "dispatch.yaml does NOT reference openrouter.ai." >&2
  echo "Copy your OpenRouter template in and add your key:  cp dispatch.openrouter.yaml dispatch.yaml" >&2
  exit 1
fi

# ---- fill goals (credentials-free) ---------------------------------------
DEST="campaigns/${NAME}/goals"; mkdir -p "$DEST"
ensure_campaigns_gitignored
echo; echo "== Filling goals -> $DEST (credentials-free) =="
for t in goals/[0-9][0-9]-*.json; do
  [ -f "$t" ] || continue
  base="$(basename "$t" .json)"
  TARGET_ORIGIN="$TARGET" SCOPE="$SCOPE" AUTH_METHOD="$AUTH" \
    REPORT_PATH="/home/kali/workspace/REPORT-$base.md" COLLECTOR="$COLLECTOR" \
    fill_goal "$t" "$DEST/$base.json"
  echo "  filled $base"
done
echo "Goals filled for: $TARGET"

# ---- resolve launch set ---------------------------------------------------
if [ "$LAUNCH" = "ask" ]; then
  echo; echo "Filled goals:"; for g in "$DEST"/*.json; do echo "  $(basename "$g")"; done
  printf 'Launch which? [all / none / 00 02 04] (default: none) ' >/dev/tty
  read -r LAUNCH </dev/tty || LAUNCH=""; [ -n "$LAUNCH" ] || LAUNCH="none"
  LAUNCH="$(normalize_selection "$LAUNCH")"
fi
case "$LAUNCH" in
  none|NONE) echo; echo "Filled only — launch later with:";
             echo "  scripts/launch-goal.sh $NAME <NN> ${CREDS_FILE:+--creds-file $CREDS_FILE}"; exit 0;;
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
echo; echo "== Launch =="
launch_sel() {
  local f="$1" pid
  if pid="$(CREDS_TEXT="$CREDS_TEXT" post_project "$f")"; then
    echo "  launched $(basename "$f") -> project $pid"
  else
    echo "  FAILED: $(basename "$f")"
  fi
}
if [ "$LAUNCH" = "all" ] || [ "$LAUNCH" = "ALL" ]; then
  for f in "$DEST"/[0-9][0-9]-*.json; do launch_sel "$f"; done
else
  # shellcheck disable=SC2086  # LAUNCH is a space-separated list of goal numbers by design
  for n in $LAUNCH; do
    m="$(resolve_goal "$NAME" "$n" || true)"
    if [ -n "$m" ]; then launch_sel "$m"; else echo "  no goal matching '$n'"; fi
  done
fi
echo; echo "Watch: $SERVER   Reports land in each worker at /home/kali/workspace/REPORT-<goal>.md"
