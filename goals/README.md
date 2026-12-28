# Template goals

Premade, reusable **campaign templates** for Cairn — one file per phase of a web
application assessment. Each file is a complete Cairn *project* (`origin` + `goal`
+ `hints`) with every target-specific value left as a `<PLACEHOLDER>`. Fill the
placeholders in, point it at a system you are **authorized** to test, and POST it.

The taxonomy follows a workflow: recon and access first, then one focused
vulnerability-class sweep per file, then a validation-and-report closeout. Run
only the phases you need, one at a time, keeping each goal's report as the handoff
to the next.

## The library

| # | File | Phase / class | Needs auth? |
|---|------|---------------|-------------|
| 00 | `00-recon-surface-map.json`      | Recon — surface map, endpoints, JS-bundle enumeration | no |
| 01 | `01-authenticated-access.json`   | Establish authenticated access, map auth/session       | yes |
| 02 | `02-access-control-idor.json`    | Broken access control — IDOR / BOLA / BFLA, priv-esc   | yes (2 identities ideal) |
| 03 | `03-injection.json`              | Injection — SQL/NoSQL, command, SSTI, CRLF             | either |
| 04 | `04-xss.json`                    | Cross-site scripting — reflected, stored, DOM          | either |
| 05 | `05-ssrf.json`                   | Server-side request forgery, incl. blind + metadata    | either (+ collector) |
| 06 | `06-auth-session.json`           | Auth & session — tokens/JWT, reset, MFA, fixation      | yes |
| 07 | `07-sensitive-exposure.json`     | Sensitive data / config exposure, secrets, headers     | either |
| 08 | `08-business-logic.json`         | Business-logic & workflow abuse                        | yes |
| 09 | `09-triage-validate-report.json` | Closeout — re-validate, dedupe, STRIDE, consolidate     | n/a |

## Schema

Every template is the exact body Cairn's `POST /projects` expects:

```json
{
  "title":   "short label shown in the dashboard",
  "origin":  "authorization + scope + guardrails (the anchoring fact)",
  "goal":    "the objective + success criteria + report gate",
  "bootstrap_enabled": true,
  "hints": [
    {"content": "technique hint", "creator": "operator"},
    {"content": "recon hint",     "creator": "operator"}
  ]
}
```

`title`, `origin` and `goal` are required and non-empty; `hints` is a list of
`{"content", "creator"}` objects (the server rejects bare strings).

- **`origin` carries the scope and the guardrails**, not a hint. Origin is an
  anchoring fact the agents re-read every OODA loop; a hint can be absorbed late.
  The in-scope host(s), the written-authorization statement, and the
  **no-availability / no-DoS / no-destructive-writes** rule all live here.
- **`goal` is AND-gated and report-gated.** Success needs a *confirmed,
  reproducible* finding **or** a documented negative verdict, each finding
  STRIDE-classified, **and** a markdown report written to `<REPORT_PATH>` before
  the project may conclude. This stops the agent from declaring victory early or
  finishing without a deliverable.
- **`hints`** are ordered `{"content","creator"}` objects: the class-specific
  technique, a recon/JS-bundle pointer, the STRIDE filing rule, and the
  "tested vs. not tested" discipline. `creator` is just a label (e.g. `operator`).

## Conventions baked into every template

- **Scope + guardrails in `origin`.** No availability, DoS, resource-exhaustion,
  load/stress or outage testing; no destructive or bulk data changes; test
  identities only; one host + same-origin API by default.
- **STRIDE by the control that fails, not the outcome.** Weak proof → Spoofing;
  genuine proof obtained by *changing* something → Tampering; genuine proof
  obtained by *reading* something → Information disclosure. Each threat written
  once; impact can still be account takeover.
- **Documented negatives.** Every ruled-out lead is recorded with the evidence
  that killed it, so a report distinguishes "tested, not vulnerable" from
  "not tested".
- **Report gate.** Four sections: Overview & attack chains; Findings (endpoint,
  minimal reproduction, evidence, STRIDE class, impact); What held up well;
  Remediations.

## Use

1. Copy a template and fill the placeholders — see [`ADAPTATION.md`](./ADAPTATION.md).
2. Keep the filled-in copy **out of git** (it holds scope and possibly creds):

   ```bash
   cp goals/02-access-control-idor.json my-run.json   # edit placeholders
   echo 'my-run.json' >> .gitignore
   ```
3. Launch it (stack up per [`../docs/DEPLOY.md`](../docs/DEPLOY.md)):

   ```bash
   curl -X POST http://localhost:8000/projects \
     -H 'Content-Type: application/json' --data @my-run.json
   ```
4. Watch the graph at `http://localhost:8000`; the report lands in the worker's
   workspace (`<REPORT_PATH>`) — copy it out with `docker cp` (see `ADAPTATION.md`).

## Authorization

These are offensive templates. Use them only against systems you own or have
explicit written permission to test, within the agreed scope and window. The
`origin` guardrails are a safety floor, not a substitute for that authorization.
