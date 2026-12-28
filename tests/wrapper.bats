#!/usr/bin/env bats
# Regression + contract tests for the campaign wrapper (scripts/lib.sh).
# Covers the two bugs we hit live (quoted selection; quote/backslash/newline in a
# value) plus the server-schema shape and the creds-free-file guarantee.

setup() {
  . "$BATS_TEST_DIRNAME/../scripts/lib.sh"
  WORK="$(mktemp -d)"
  cd "$WORK"
  cat > tpl.json <<'JSON'
{
  "title": "Test goal — <TARGET_ORIGIN>",
  "origin": "Assess <TARGET_ORIGIN>. Scope: <SCOPE>. Creds (<TEST_CREDENTIALS>) auth via <AUTH_METHOD>. Report to <REPORT_PATH>. Collector <COLLECTOR>.",
  "goal": "Find issues at <TARGET_ORIGIN>.",
  "bootstrap_enabled": true,
  "hints": [ {"content": "a hint about <SCOPE>", "creator": "operator"} ]
}
JSON
}
teardown() { cd /; rm -rf "$WORK"; }

fill() { # fill the fixture with non-secret placeholders
  TARGET_ORIGIN="https://t.test/" SCOPE="t only" AUTH_METHOD="log in at /login" \
    REPORT_PATH="/home/kali/workspace/R.md" COLLECTOR="c.oast.site" \
    fill_goal tpl.json g.json
}

@test "normalize_selection strips quotes" {
  run normalize_selection '"00"'
  [ "$output" = "00" ]
}

@test "normalize_selection turns commas into spaces" {
  run normalize_selection '00,02,04'
  [ "$output" = "00 02 04" ]
}

@test "resolve_goal finds a goal by its number" {
  mkdir -p campaigns/c/goals
  echo '{}' > campaigns/c/goals/02-access.json
  run resolve_goal c 02
  [ "$status" -eq 0 ]
  [ "$output" = "campaigns/c/goals/02-access.json" ]
}

@test "resolve_goal returns non-zero when no goal matches" {
  mkdir -p campaigns/c/goals
  run resolve_goal c 99
  [ "$status" -ne 0 ]
}

@test "read_creds_file parses username and password" {
  printf '# creds\nusername=alice@example.test\npassword=s3cret\n' > .creds
  run read_creds_file .creds
  [ "$output" = "username: alice@example.test, password: s3cret" ]
}

@test "ensure_campaigns_gitignored adds campaigns/ exactly once" {
  : > .gitignore
  ensure_campaigns_gitignored >/dev/null
  ensure_campaigns_gitignored >/dev/null
  [ "$(grep -c '^campaigns/$' .gitignore)" -eq 1 ]
}

@test "fill_goal substitutes non-secret placeholders, keeps the creds token, writes NO creds" {
  fill
  python3 -c "import json; json.load(open('g.json'))"   # valid JSON
  grep -q 'https://t.test/' g.json                      # target substituted
  grep -q '<TEST_CREDENTIALS>' g.json                   # creds token preserved
  ! grep -qi 'password:' g.json                         # no creds written to disk
}

@test "build_project_body injects quote/backslash/newline creds and stays valid JSON (schema-correct)" {
  fill
  creds=$'username: u, password: p"w\\back\nline2'
  CREDS_TEXT="$creds" run build_project_body g.json
  [ "$status" -eq 0 ]
  printf '%s' "$output" > body.json
  CREDS_EXPECT="$creds" python3 - body.json <<'PY'
import sys, os, json
d = json.load(open(sys.argv[1], encoding='utf-8'))
assert d["title"].strip() and d["origin"].strip() and d["goal"].strip(), "required field empty"
assert isinstance(d["hints"], list) and all(
    isinstance(h, dict) and {"content", "creator"} <= set(h) for h in d["hints"]), "hints not {content,creator} objects"
assert "<TEST_CREDENTIALS>" not in d["origin"], "creds token not resolved"
assert os.environ["CREDS_EXPECT"] in d["origin"], "creds not injected verbatim"
PY
}

@test "build_project_body with no creds falls back to unauthenticated and stays valid" {
  fill
  run build_project_body g.json
  [ "$status" -eq 0 ]
  printf '%s' "$output" > body.json
  python3 - body.json <<'PY'
import sys, json
d = json.load(open(sys.argv[1], encoding='utf-8'))
assert "unauthenticated" in d["origin"], "no unauth fallback"
assert "<TEST_CREDENTIALS>" not in d["origin"]
PY
}

@test "build_project_body appends a prior-stage seed hint" {
  fill
  echo "recon: found /api/login" > R.md
  SEED_FILE="R.md" run build_project_body g.json
  [ "$status" -eq 0 ]
  printf '%s' "$output" > body.json
  python3 - body.json <<'PY'
import sys, json
d = json.load(open(sys.argv[1], encoding='utf-8'))
assert any(h.get("creator") == "prior-stage" for h in d["hints"]), "seed hint missing"
assert any("recon: found /api/login" in h.get("content", "") for h in d["hints"]), "seed content missing"
PY
}
