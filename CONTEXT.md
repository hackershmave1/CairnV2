# Context — campaign wrapper

Glossary for the operator-facing campaign tooling in `scripts/`. Terms only; no
implementation detail. Decisions live in `docs/adr/`.

## Terms

- **Deployment root** — the directory a Cairn deployment runs from: holds
  `dispatch.yaml`, `docker-compose.yaml`, `goals/`, `campaigns/`. Every wrapper
  script must be run from here and refuses to run elsewhere.

- **Goal template** — a reusable, placeholder-only campaign file under `goals/`
  (`NN-<phase>.json`). Carries `<TARGET_ORIGIN>`, `<SCOPE>`, `<AUTH_METHOD>`,
  `<TEST_CREDENTIALS>`, `<REPORT_PATH>`, `<COLLECTOR>`. Committed to the repo.

- **Filled goal / campaign file** — a goal template with the placeholders
  substituted for one engagement, written under `campaigns/<name>/goals/`.
  Local-only run data, never committed. Credentials are **not** written into it
  (see ADR 0002).

- **Campaign** — one engagement against one target. On disk:
  `campaigns/<name>/{goals,artifacts,evidence,monitor}`. `<name>` defaults to the
  target host.

- **Stage** — one goal/phase of a campaign (recon, access, a vuln class, triage).
  Each stage is launched as its own Cairn **project**.

- **Project** — Cairn's unit of work: one `{title, origin, goal, hints}` posted to
  the server, with its own fact-graph. One filled goal becomes one project.

- **Worker container** — the per-project Kali container Cairn's dispatcher spawns,
  named `cairn-dispatch-<project_id>`, with the agent's workspace at
  `/home/kali/workspace`.

- **Hint** — operator-supplied context injected into a project
  (`{content, creator}`), absorbed by the agents on their next loop. Used to carry
  one stage's findings into the next (**seeding**).

- **Run data** — everything produced for/by a campaign (filled goals, artifacts,
  reports, monitor logs). Lives under `campaigns/` and is gitignored.
