# Campaign wrapper

Operator tooling for running Cairn campaigns. A thin layer over Cairn's documented
HTTP API + Docker (see `docs/adr/0001`); credentials are never written to disk
(`docs/adr/0002`). Run every script from the **deployment root**.

| Script | What it does |
|--------|--------------|
| `setup-campaign.sh` | Guided wizard (or flags): fill a target into every goal template → `campaigns/<name>/goals/` (creds-free), confirm the OpenRouter backend, bring the stack up, launch the goals you pick. |
| `launch-goal.sh` | Launch one filled goal as a project; optionally seed a prior stage's report as a hint (`--seed`/`--seed-last`) and inject creds (`--creds-file`). |
| `add-hint.sh` | Inject a hint into a running project (live steering). |
| `reorganize-campaigns.sh` | One-time: organize scattered run data into `campaigns/<name>/{goals,artifacts,evidence,monitor}`. |
| `lib.sh` | Shared library the above `source`. Single home of the API coupling and in-memory creds injection. |

## Credentials

Never stored in a campaign file. Two sources, both injected into the POST only:

- **Paste** — the `setup-campaign.sh` wizard reads a username/password (hidden) and keeps them in memory.
- **`--creds-file <path>`** — a gitignored file of `username=…` / `password=…` lines, for non-interactive/repeatable runs.

Cairn persists `origin` (with creds) in its graph and worker logs regardless, so **use test creds and rotate after the run.**

## Tests

```bash
shellcheck -x scripts/*.sh     # lint
bats tests/                    # regression + contract tests
```

CI runs both on any change under `scripts/` or `tests/` (`.github/workflows/wrapper-ci.yml`).
The suite locks the two bugs we hit live — a quoted `"00"` selection, and a
quote/backslash/newline in a credential — plus the server-schema shape and the
no-creds-in-files guarantee.
