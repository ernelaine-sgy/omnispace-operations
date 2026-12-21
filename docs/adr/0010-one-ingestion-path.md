# ADR 0010: one ingestion path (loader + bridge), sync-runner retired

Status: **decided** 22 Dec 2026 (owner chose the system review's "data reliability" work). Supersedes ADR 0008.

## Context
The system review (Dec 2026, issues I-01 and I-02) found three overlapping ways to bring store data into the central
warehouse:
1. the GitHub Actions loader (`warehouse-sync.yml`, `loader/actions_sync.py`) followed by the bridge
   (`central-sync.yml`, `bridge/central_sync.sh`): the path that actually loads every organization;
2. the `sync-runner` Edge Function (ADR 0008): deployed, but never scheduled (no pg_cron job), so it never ran;
3. the store push receiver (migration 35 and a live-only migration, `supabase/live_only/`): one test push recorded.

Three code bases to secure and test, for one job.

## Decision
- The loader and bridge are the only ingestion path. Data Integration's "Sync now" and Automation Workflows start
  `warehouse-sync.yml` (PR 58).
- The `sync-runner` Edge Function code and its runner tests are removed from the repository (this PR). The deployed
  function is undeployed by the owner in the Supabase dashboard (Edge Functions → sync-runner → Delete); nothing calls it.
- Migration 29's SQL helpers stay: the bridge uses `integration.finish_batch`, `finish_run` and the checkpoint
  functions, and `supabase/tests/m6_runner.sql` still tests them.
- Store push is parked, not removed: its database objects stay until a migration decides them together with the
  live-only migration (see `docs/migration-parity.md`). Pages refresh by polling every 60 seconds without it.

## Consequences
- How fresh data is, and whether a sync failed, are read from the batches the bridge writes (migration 59:
  `api.data_freshness_v1()` and the `sync_failed` Action Center rule).
- `scripts/mutation_check_runner.sh` is removed with the code it tested.
