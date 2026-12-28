# 0002 — Credentials are never written into campaign files

Status: Accepted (2026-12-28)

## Context

Goal templates carry a `<TEST_CREDENTIALS>` placeholder, which the wrapper filled
into the on-disk campaign files under `campaigns/<name>/goals/`. Two problems:

1. The repo `.gitignore` did not cover `campaigns/` (only the old flat
   `campaign-*.json`), so filled files with plaintext creds were committable.
2. Even with that fixed, the creds sat in a second at-rest copy on disk.

Separately, Cairn stores `origin` — which carries the credentials — in its SQLite
fact-graph and in worker-container logs. That server-side exposure is inherent to
Cairn's design and outside the wrapper's control.

## Decision

The on-disk campaign files are written **credentials-free**. Credentials are read
at launch time and injected into the `POST /projects` body **in memory only** —
never persisted to a campaign file.

Because Cairn still persists `origin` (with creds) server-side, the operational
control stands: **use throwaway test credentials only, and rotate them after the
engagement.**

As defence-in-depth, `campaigns/` is in `.gitignore`, and the scripts enforce that
entry (append it if missing) rather than assuming it.

## Consequences

- Removes the git-commit risk and the second on-disk copy of credentials.
- Credential sources (resolved): **interactive paste** at launch (kept in memory,
  for quick/test runs) and a **gitignored `--creds-file`** (default
  `campaigns/<name>/.creds`) for non-interactive or repeatable runs. Both inject
  into the POST in memory; neither writes to the campaign JSON, and the creds-file
  is never committed or placed on the command line. A stronger policy for real
  production-client credentials (secrets manager, or a rule against using real
  creds at all) is **deferred** to a future ADR when a real engagement needs it.
- Credentials still exist server-side in Cairn's graph and worker logs; this is
  documented, not eliminated. Test creds + rotation remain mandatory.
