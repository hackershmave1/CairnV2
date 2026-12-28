#!/usr/bin/env bash
# scripts/lib.sh — shared helpers for the Cairn campaign wrapper.
# Sourced by setup-campaign.sh, launch-goal.sh, add-hint.sh, reorganize-campaigns.sh.
# This is the single home of the Cairn API coupling (ADR 0001) and the in-memory
# credential injection (ADR 0002). Callers own `set -eu`; this file sets none.
# shellcheck shell=bash

: "${SERVER:=http://localhost:8000}"

# --- environment guards ----------------------------------------------------

require_deployment_root() {
  if [ ! -f docker-compose.yaml ] || [ ! -f dispatch.yaml ]; then
    echo "ERROR: run from the Cairn deployment root (dispatch.yaml / docker-compose.yaml not found)." >&2
    return 1
  fi
}

# Run data (filled campaigns, reports) can hold creds — enforce, don't assume.
ensure_campaigns_gitignored() {
  if [ -f .gitignore ] && grep -qxF 'campaigns/' .gitignore; then
    return 0
  fi
  printf 'campaigns/\n' >> .gitignore
  echo "Added 'campaigns/' to .gitignore (run data holds creds — keep it local)."
}

# --- prompts ---------------------------------------------------------------

ask() { # ask "prompt" "default" -> echoes the answer (default when blank)
  local p="$1" d="${2:-}" a=""
  if [ -n "$d" ]; then printf '%s [%s]: ' "$p" "$d" >/dev/tty; else printf '%s: ' "$p" >/dev/tty; fi
  read -r a </dev/tty || a=""
  if [ -n "$a" ]; then printf '%s\n' "$a"; else printf '%s\n' "$d"; fi
}

confirm() { # confirm "question" -> 0 for yes; ASSUME_YES=1 forces yes
  [ "${ASSUME_YES:-0}" = 1 ] && return 0
  local a=""
  printf '%s [y/N] ' "$1" >/dev/tty
  read -r a </dev/tty || a=""
  case "$a" in y|Y|yes|YES) return 0;; *) return 1;; esac
}

# --- selection / goal resolution ------------------------------------------

# Tolerate quotes and commas pasted into a goal selection ("00", 00,02 -> 00 02).
normalize_selection() { printf '%s' "$1" | tr -d "\"'" | tr ',' ' '; }

resolve_goal() { # <campaign> <num> -> echoes the goal file path, returns 1 if none
  local camp="$1" num="$2"
  local matches=( "campaigns/$camp/goals/$num"-*.json )
  [ -e "${matches[0]}" ] || return 1
  printf '%s\n' "${matches[0]}"
}

# --- credentials (never persisted to a campaign file; ADR 0002) ------------

# Read a gitignored creds file (username=.../password=... lines) -> "username: U, password: P".
read_creds_file() {
  CREDS_PATH="$1" python3 <<'PY'
import os
u = p = ''
for line in open(os.environ['CREDS_PATH'], encoding='utf-8'):
    line = line.strip()
    if not line or line.startswith('#') or '=' not in line:
        continue
    k, v = line.split('=', 1); k = k.strip().lower(); v = v.strip()
    if k in ('username', 'user', 'email'): u = v
    elif k in ('password', 'pass', 'pw'): p = v
if not u and not p:
    raise SystemExit("creds file has no username=/password= lines: " + os.environ['CREDS_PATH'])
print(f"username: {u}, password: {p}")
PY
}

# --- goal filling (creds-free) ---------------------------------------------

# fill_goal <template> <out> — substitutes the NON-secret placeholders on the
# parsed JSON object and leaves <TEST_CREDENTIALS> as a token for launch-time
# injection. env (non-secret): TARGET_ORIGIN SCOPE AUTH_METHOD REPORT_PATH COLLECTOR
fill_goal() {
  TPL="$1" OUT="$2" \
  TARGET_ORIGIN="${TARGET_ORIGIN:-}" SCOPE="${SCOPE:-}" AUTH_METHOD="${AUTH_METHOD:-}" \
  REPORT_PATH="${REPORT_PATH:-}" COLLECTOR="${COLLECTOR:-}" python3 <<'PY'
import os, json
d = json.load(open(os.environ['TPL'], encoding='utf-8'))
repl = {
    '<TARGET_ORIGIN>': os.environ.get('TARGET_ORIGIN', ''),
    '<SCOPE>':         os.environ.get('SCOPE', ''),
    '<AUTH_METHOD>':   os.environ.get('AUTH_METHOD', ''),
    '<REPORT_PATH>':   os.environ.get('REPORT_PATH', ''),
    '<COLLECTOR>':     os.environ.get('COLLECTOR', ''),
}  # <TEST_CREDENTIALS> deliberately absent — stays a token, resolved at launch
def sub(s):
    for k, v in repl.items():
        s = s.replace(k, v)
    return s
for k in ('title', 'origin', 'goal'):
    if isinstance(d.get(k), str):
        d[k] = sub(d[k])
for h in d.get('hints', []):
    if isinstance(h, dict) and isinstance(h.get('content'), str):
        h['content'] = sub(h['content'])
with open(os.environ['OUT'], 'w', encoding='utf-8') as fh:
    json.dump(d, fh, ensure_ascii=False, indent=2); fh.write('\n')
PY
}

# --- POST builders / senders (the API coupling; ADR 0001) ------------------

# build_project_body <goal-file> -> echoes the POST /projects body.
# Works on the parsed object (so any value is JSON-safe), injects creds, optional seed.
# env: CREDS_TEXT (optional), SEED_FILE (optional), SEED_CREATOR (optional), SEED_CAP (optional)
build_project_body() {
  GOAL="$1" CREDS_TEXT="${CREDS_TEXT:-}" SEED_FILE="${SEED_FILE:-}" \
  SEED_CREATOR="${SEED_CREATOR:-prior-stage}" SEED_CAP="${SEED_CAP:-8000}" python3 <<'PY'
import os, json
d = json.load(open(os.environ['GOAL'], encoding='utf-8'))
creds = os.environ.get('CREDS_TEXT') or 'none (unauthenticated assessment)'
def sub(s): return s.replace('<TEST_CREDENTIALS>', creds)
for k in ('title', 'origin', 'goal'):
    if isinstance(d.get(k), str):
        d[k] = sub(d[k])
d.setdefault('hints', [])
for h in d['hints']:
    if isinstance(h, dict) and isinstance(h.get('content'), str):
        h['content'] = sub(h['content'])
sf = os.environ.get('SEED_FILE')
if sf:
    cap = int(os.environ.get('SEED_CAP', '8000'))
    t = open(sf, encoding='utf-8').read()
    if len(t) > cap:
        t = t[:cap] + "\n\n...[truncated — see artifacts/]"
    d['hints'].append({'content': "Context carried from the prior stage (" + os.path.basename(sf) +
                       "). Leads to re-verify, not confirmed facts:\n\n" + t,
                       'creator': os.environ.get('SEED_CREATOR', 'prior-stage')})
for k in ('title', 'origin', 'goal'):  # server requires these non-empty
    if not (isinstance(d.get(k), str) and d[k].strip()):
        raise SystemExit("goal is missing a non-empty '%s'" % k)
print(json.dumps(d, ensure_ascii=False))
PY
}

# post_project <goal-file> -> POSTs and echoes the new project id. env as build_project_body.
post_project() {
  local gf="$1" body resp
  body="$(build_project_body "$gf")" || return 1
  resp="$(printf '%s' "$body" | curl -fsS -X POST "$SERVER/projects" \
          -H 'Content-Type: application/json' --data @-)" || return 1
  printf '%s' "$resp" | python3 -c 'import sys, json
try:
 d = json.load(sys.stdin); print(d.get("id") or d.get("project", {}).get("id") or "?")
except Exception: print("?")'
}

# post_hint <project_id> <content|@file> [creator]
post_hint() {
  local pid="$1" src="$2" creator="${3:-operator}" body
  body="$(SRC="$src" CREATOR="$creator" python3 <<'PY'
import os, json
src = os.environ['SRC']
content = open(src[1:], encoding='utf-8').read() if src.startswith('@') else src
content = content.strip()
assert content, "hint content is empty"
print(json.dumps({"content": content, "creator": os.environ['CREATOR']}))
PY
)" || return 1
  printf '%s' "$body" | curl -fsS -X POST "$SERVER/projects/$pid/hints" \
    -H 'Content-Type: application/json' --data @-
}
