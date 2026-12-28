# 0001 — The campaign wrapper is a thin layer over Cairn's documented API

Status: Accepted (2026-12-28)

## Context

The `cairncli` tool (subcommands `setup`, `launch`, `hint`, `fetch`, `wait`,
`status`, `chain`, `organize`) automates running Cairn campaigns. Cairn is upstream
`oritera/Cairn`; this repo (`hackershmave1/CairnV2`) is a fork we pull from. We
needed to decide how much of Cairn the wrapper may reach into.

## Decision

The wrapper owns only the **operator lifecycle**: filling goal templates with a
target, launching / seeding / hinting campaigns, and organizing run data on disk.
It talks to Cairn **only through the server's HTTP API and Docker**, treating
those as an external contract. It does not reconstruct or depend on Cairn
internals (prompts, scheduler, worker management, DB layout).

Everything the wrapper "knows" about Cairn is an explicit **coupling point** that
must be re-checked whenever we pull upstream:

- `POST /projects` body: `{title, origin, goal, bootstrap_enabled, hints: [{content, creator}]}` — `title`, `origin`, `goal` required non-empty; `hints` items are objects, not strings.
- `POST /projects/{project_id}/hints` body: `{content, creator}`.
- Worker container name prefix: `cairn-dispatch-<project_id>` (dispatcher `_PREFIX`).
- Worker agent workspace: `/home/kali/workspace`.

## Consequences

- Cheap to maintain and survives most upstream changes, since we don't fork logic.
- If upstream changes the request schema or container naming, the wrapper breaks —
  this is the risk the regression tests (see the test work item) and the coupling
  list above exist to catch. A `422` with "Field required: title" / "Input should
  be a valid dictionary" is the signature of a schema drift.
