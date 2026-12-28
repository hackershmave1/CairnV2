"""Regression + contract tests for cairncli pure logic (stdlib unittest; no network)."""
import json
import os
import sys
import tempfile
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)
import cairncli as c  # noqa: E402

GOAL = {
    "title": "Access control — <TARGET_ORIGIN>",
    "origin": "Assess <TARGET_ORIGIN>. Scope <SCOPE>. Creds (<TEST_CREDENTIALS>) via <AUTH_METHOD>. Report <REPORT_PATH>. Coll <COLLECTOR>.",
    "goal": "Find IDOR at <TARGET_ORIGIN>.",
    "bootstrap_enabled": True,
    "hints": [{"content": "a hint about <SCOPE>", "creator": "operator"}],
}


class Pure(unittest.TestCase):
    def test_normalize_selection_strips_quotes_and_commas(self):
        self.assertEqual(c.normalize_selection('"00"'), ["00"])
        self.assertEqual(c.normalize_selection("00,02,04"), ["00", "02", "04"])

    def test_parse_creds(self):
        self.assertEqual(c.parse_creds("# c\nusername=a@b\npassword=s3cret\n"),
                         "username: a@b, password: s3cret")
        with self.assertRaises(ValueError):
            c.parse_creds("# nothing here\n")

    def test_fill_leaves_creds_token_and_substitutes_rest(self):
        subs = {"<TARGET_ORIGIN>": "https://t.test/", "<SCOPE>": "s",
                "<AUTH_METHOD>": "log in at /login", "<REPORT_PATH>": "/w/R.md", "<COLLECTOR>": "c"}
        d = c.fill_goal_obj(GOAL, subs)
        self.assertIn("https://t.test/", d["title"])
        self.assertIn("log in at /login", d["origin"])
        self.assertIn("<TEST_CREDENTIALS>", d["origin"])  # token preserved for launch-time injection

    def test_build_body_injects_quote_backslash_newline_creds(self):
        creds = 'username: u, password: p"w\\back\nline2'
        d = c.build_body(GOAL, creds_text=creds)
        d2 = json.loads(json.dumps(d))  # must survive a JSON round-trip
        self.assertIn(creds, d2["origin"])
        self.assertNotIn("<TEST_CREDENTIALS>", d2["origin"])
        self.assertTrue(all({"content", "creator"} <= set(h) for h in d2["hints"]))

    def test_build_body_unauth_fallback(self):
        d = c.build_body(GOAL)
        self.assertIn("unauthenticated", d["origin"])
        self.assertNotIn("<TEST_CREDENTIALS>", d["origin"])

    def test_build_body_appends_seed_hint(self):
        d = c.build_body(GOAL, seed_text="recon: found /api/login", seed_name="stage 00")
        self.assertTrue(any(h.get("creator") == "prior-stage"
                            and "recon: found /api/login" in h.get("content", "") for h in d["hints"]))

    def test_build_body_rejects_empty_required_field(self):
        bad = dict(GOAL); bad["title"] = "  "
        with self.assertRaises(ValueError):
            c.build_body(bad)

    def test_host_from_target(self):
        self.assertEqual(c.host_from_target("https://dashboard.cmpentest.link/x"), "dashboard.cmpentest.link")

    def test_base_domain(self):
        self.assertEqual(c.base_domain("app.x.kurocyber.com"), "kurocyber.com")
        self.assertEqual(c.base_domain("kurocyber.com"), "kurocyber.com")

    def test_scope_text(self):
        single = c.scope_text("https://app.kurocyber.com/")
        self.assertIn("app.kurocyber.com", single)
        self.assertIn("same-origin", single)
        subs = c.scope_text("https://app.kurocyber.com/", subdomains=True)
        self.assertIn("kurocyber.com and all its subdomains", subs)
        self.assertIn("*.kurocyber.com", subs)

    def test_match_project_tolerates_target_suffix(self):
        projects = [
            {"id": "proj_010", "title": "Injection (SQL/NoSQL/command/SSTI)"},               # no suffix
            {"id": "proj_014", "title": "Injection (SQL/NoSQL/command/SSTI)"},               # newest match
            {"id": "proj_020", "title": "Access control (IDOR/BOLA/BFLA) — https://t.test/"},
        ]
        goal_title = "Injection (SQL/NoSQL/command/SSTI) — https://t.test/"
        self.assertEqual(c.match_project(projects, goal_title), "proj_014")  # newest, suffix-tolerant
        self.assertIsNone(c.match_project(projects, "Totally Different Phase — x"))

    def test_filter_log_keeps_only_this_project(self):
        text = ("INFO scheduler.loop dispatched reason project=proj_014 worker=x\n"
                "INFO scheduler.loop dispatched reason project=proj_002 worker=y\n"
                "INFO tasks.common starting container exec container=cairn-dispatch-proj_014\n")
        lines = c.filter_log(text, "proj_014")
        self.assertEqual(len(lines), 2)
        self.assertTrue(all("proj_014" in ln for ln in lines))


class ResolveGoal(unittest.TestCase):
    def test_resolve_goal_hit_and_miss(self):
        with tempfile.TemporaryDirectory() as d:
            os.makedirs(os.path.join(d, "campaigns", "c", "goals"))
            with open(os.path.join(d, "campaigns", "c", "goals", "02-access.json"), "w") as fh:
                fh.write("{}")
            cwd = os.getcwd(); os.chdir(d)
            try:
                self.assertTrue(c.resolve_goal("c", "02").endswith("02-access.json"))
                self.assertIsNone(c.resolve_goal("c", "99"))
            finally:
                os.chdir(cwd)


if __name__ == "__main__":
    unittest.main()
