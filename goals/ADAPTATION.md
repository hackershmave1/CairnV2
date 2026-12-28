# Adaptation — filling in the templates

Every template uses angle-bracket placeholders. Replace them before launching.
Do a find-and-replace across your copy; none of the defaults are safe to leave
as-is except where noted.

## Placeholders

| Placeholder | What to put | Example |
|-------------|-------------|---------|
| `<TARGET_ORIGIN>` | Base URL of the app you are authorized to test | `https://app.example.test` |
| `<SCOPE>` | The exact in-scope hosts/paths. Narrow this to your SOW | `app.example.test and its /api/* only` |
| `<AUTH_METHOD>` | How the agent should authenticate | `the login form at /login`, `a Bearer token in Authorization`, `an API key header X-Api-Key` |
| `<TEST_CREDENTIALS>` | **Not filled into the file.** The wrapper leaves this token in place and injects creds into the POST at launch (see below). | — |
| `<REPORT_PATH>` | Where the agent writes its markdown report, inside the worker | `/home/kali/workspace/REPORT.md` (default — see "Getting the report out") |
| `<COLLECTOR>` | Out-of-band callback host for blind SSRF (`05`) only | your interactsh / Collaborator / webhook.site subdomain |

Tips:

- **Tighten `<SCOPE>`** to match your written authorization. The default allows
  one host plus its same-origin API; if your SOW is narrower, say so here — the
  agent re-reads `origin` every loop.
- **Credentials are never written to the campaign file** (ADR 0002). The `setup-campaign.sh`
  wizard takes them as a pasted username/password and keeps them in memory; `launch-goal.sh`
  and `setup-campaign.sh --creds-file <path>` read a gitignored `username=`/`password=` file.
  Either way they are injected into the `POST` only. Cairn still stores `origin` (with the
  creds) in its SQLite graph and worker logs server-side, so: **test accounts only, rotate
  after the run.** If you hand-edit a template and fill `<TEST_CREDENTIALS>` yourself, you
  defeat this — leave the token in place and let the wrapper inject.
- **Give `02` two identities** (two users, or a low-priv and a higher-priv account)
  so it can compare authorized vs. unauthorized responses. With one account it can
  still test unauthenticated-vs-authenticated, but cross-user IDOR needs two.
- **`05` needs a live `<COLLECTOR>`.** Without an out-of-band endpoint, blind SSRF
  cannot be confirmed and the goal will (correctly) return a negative.

## Keep secrets out of git

The templates themselves are safe to commit — they contain only placeholders.
Your **filled-in copies** are not. Either keep them outside the repo or ignore them:

```bash
echo 'my-run.json' >> .gitignore
# or namespace them:
echo 'goals/_runs/' >> .gitignore
```

## Getting the report out

Each template gates completion on a markdown report at `<REPORT_PATH>`, which the
agent writes **inside the worker container** (the Kali workspace), not on your host.
After the run, copy it out:

```bash
# find the worker container for the project
docker ps --filter name=cairn-dispatch-proj_

# copy the report (and anything else the agent saved) to the host
docker cp <worker-container-id>:/home/kali/workspace/REPORT.md ./REPORT.md
docker cp <worker-container-id>:/home/kali/workspace/. ./run-artifacts/
```

Set `completed_action: "stop"` (not `"remove"`) in `dispatch.yaml` so finished
worker containers stick around long enough to copy artifacts out.

## Adjusting the success bar

- To let the agent stop at the **first** confirmed finding rather than sweeping,
  trim the goal's objective — but keep the report gate.
- To run a goal purely as a **negative-confirmation** pass (prove a class is
  *not* present), the "documented negative verdict" branch already covers it; no
  edit needed.
- `bootstrap_enabled: true` lets the agent attempt a direct solve before
  branching into reason/explore. Set it to `false` if you want it to go straight
  to structured exploration.
