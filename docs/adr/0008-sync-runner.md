# ADR 0008: the sync runner (Milestone 6, closes D4)

> **Superseded by [ADR 0010](0010-one-ingestion-path.md) (22 Dec 2026).** The runner was never scheduled; the GitHub
> Actions loader and bridge became the one ingestion path, and the runner's code was removed. Its SQL helpers in
> migration 29 stay, because the bridge uses them.

Status: **built and tested locally** (2026-12-13). **Not deployed.** Needs:
- migrations 21 to 29 on the central project (D23, D24, D25);
- the Edge Function deployed;
- the pg_cron schedule;
- at least one organization with the gateway installed.

## Decision (follows the System Documentation and ADR 0005; no competing design)
- **Runtime:** a Supabase Edge Function, `sync-runner`, started by pg_cron every 5 minutes through pg_net. Each
  organization is pulled when its own interval (default 60 minutes) is due, or at once after "Sync now".
- **Source access:** HTTPS to each organization's `omnispace_sync` gateway, signed in as its sync account with the
  publishable key (ADR 0005).
- **Central database access:** the function connects with the project's server-side database URL
  (`SUPABASE_DB_URL`, provided by Supabase to Edge Functions only) and runs **every** statement inside a transaction
  after `SET LOCAL ROLE omnispace_worker`.
  - The worker role stays NOLOGIN, so there is no new password.
  - What the runner can do is exactly what the worker is granted: the integration functions, `load_page`,
    `refresh_changed`, sync logs.
  - Migration 29 makes `postgres` a member of the worker role so the switch is allowed.
- **Secrets:**
  - The sync password is stored in Supabase Vault by `api.admin_configure_connection` (Super Admin, MFA, audited
    without the password). The connection row holds only the Vault id.
  - The runner reads the decrypted password through `integration.connection_credentials` (worker only; not even a
    Super Admin can call it).
  - The publishable key and sync e-mail are stored as plain columns.
  - The runner's invocation token is an Edge Function secret, and the same value is in Vault for the pg_cron job.

## One run
1. `due_connections(now)`: enabled, active source system, no batch running, and (never synced, or past schedule,
   or Sync now).
2. Per organization:
   - Sign in, then `meta()` -> `record_capability`. This refuses another organization's adapter
     (`ORG_CODE_MISMATCH`) or another contract version, and returns the entities to pull in dependency order:
     products, order_lines, returns (if supported), control_totals, expenses, targets, inventory (if supported).
   - Per entity, `next_window` gives the start. Then, window by window (at most 45 days, ending one minute before now):
     - `open_batch`;
     - page through `get_page` with the composite cursor (page size 500, the contract allows up to 1000);
     - each page goes to `load_page`, then `record_cursor`;
     - `finish_batch` closes the batch, which advances the checkpoint and, when the whole window was answered, the
       watermark.
   - `reporting.refresh_changed()`, then `finish_run` (status, freshness, last error code), and a sync log entry.
     A failed run still refreshes what did load.
3. `mark_stale` (no success for two intervals) and `purge_raw_records` (30 days).

## Correctness decisions found by testing
- **Watermark** (`integration.sync_watermark`). The M3 checkpoint only moves when a row arrives. Without a "scanned
  up to here" watermark, an entity with no data, or a run that stopped inside empty windows, rescanned the same empty
  windows from 2024 on every run and never progressed. The resumability test found this.
  - `next_window` starts at the later of checkpoint and watermark.
  - A budget stop inside a window advances only the checkpoint, never the watermark, so no unread row is skipped.
- **Cursor on the last page.** The adapter returns `next` only when more rows exist, so on the last page the cursor
  comes from the last record's key. The key fields match both adapters' record keys. On every non-final page the
  derived key is compared with the adapter's own `next.key`, and a mismatch fails the batch (`CURSOR_KEY_MISMATCH`)
  rather than risk skipping rows.
- **JSON parameters** are passed to postgres.js as objects. Stringifying first double-encoded them; the sync log's
  JSON-object constraint caught it.
- **Budgets:**
  - **Pages:** at most 400 per run.
  - **Time:** no new page is started after 120 s (the Free-plan Edge Function limit is 150 s).
  - **Resuming:** the run stops cleanly and keeps the organization due, so a long first backfill continues on the
    next 5-minute tick.
  - **Minimum:** a budget below 10 pages is refused, because every run touches every entity once.
- **Retries:** network errors, 429 and 5xx are retried 3 times with growing delays. Sign-in, gateway refusal, a
  missing gateway, a bad request and a bad response fail at once with a short code (`AUTH_FAILED`, `GATEWAY_DENIED`,
  `GATEWAY_MISSING`, `SOURCE_REJECTED_REQUEST`, `BAD_RESPONSE`, `SOURCE_UNREACHABLE`, ...).
- **Nothing sensitive is logged.** The sync log never receives the password, token or key (tested). The Edge Function
  logs only an error's class name.

## Files
| File | Role | Tested here |
|---|---|---|
| `supabase/migrations/20261212000029_sync_runner_support.sql` | SQL side | `supabase/tests/m6_runner.sql` (49), `scripts/mutation_check_m6.sh` (17/17) |
| `supabase/functions/sync-runner/runner.ts`, `source.ts`, `db.ts` | runner code (no runtime-specific APIs) | `supabase/functions/sync-runner/test/run_tests.mjs` (37), `scripts/mutation_check_runner.sh` |
| `supabase/functions/sync-runner/index.ts` | Deno entry: token check, DB client, `runOnce` | **No**: Deno is not run locally |
| `supabase/deploy/schedule_sync_runner.sql` | pg_cron + pg_net + Vault token | **No**: pg_cron/pg_net are not in the local database |
| `supabase/rollback/rollback_m6_sync_runner.sql` | rollback | `scripts/test_rollback.sh m6` |

## How the runner test works, and its limits
`run_tests.mjs` builds both stores from the approved baseline with the 030 gateway, builds the central database from
all migrations, configures and enables the connections through the Super Admin RPCs, and runs the real runner code.

**Imitated:** only each store's Supabase HTTP layer. The test server answers like Auth (password grant, logout) and
like PostgREST for the two RPCs:
- it switches to `authenticated` or `anon` with `request.jwt.claims`;
- it calls the **real** `omnispace_sync` functions;
- it maps SQLSTATEs to HTTP the way PostgREST does.

**Checked:**
- a full backfill through HTTP: KpopHAVEN 933 lines, all days reconciled; ProSportsGear 729 lines;
- summaries refreshed and checkpoints set; not due again for 60 minutes;
- Sync now;
- an incremental change: only the changed rows are pulled, and reconciliation and summaries are updated;
- wrong password, gateway allow-list removed, store unreachable, two transient 503s retried, wrong store;
- no secrets in logs;
- a page budget too small is refused;
- 21 small runs end identical to one big run.

**What a live test must still show:** real Supabase Auth and PostgREST, the Deno runtime, the 150-second limit,
pg_cron/pg_net, and Vault encryption.
