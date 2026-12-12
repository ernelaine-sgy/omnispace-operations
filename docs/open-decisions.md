# Open decisions (from the Milestone 0 plan)
| ID | Issue | Recommendation | Status |
|---|---|---|---|
| D1 | fact_returns grain | Line grain; key (org_key, source_return_id, source_return_line_id) | Awaiting approval |
| D2 | Sales key | source_order_line_id primary; (order, line_no) secondary unique | Awaiting approval |
| D3 | Adapter transport/auth (reader role is NOLOGIN) | Spike a dedicated LOGIN role vs Data API in staging | **Open.** Blocks the rest of M3: worker login, connection configuration, running a sync |
| D4 | Sync runtime | Python worker + DB queue; pg_cron only enqueues | Open |
| D5 | Composite per-entity cursor table | integration.entity_cursor | **Resolved**: built as `integration.sync_checkpoint` on the owner's instruction of 2026-12-13 (ADR 0004) |
| D6 | Batch reversal needs row history | Decide in M4 before facts | Open |
| D7 | Role source of truth | Profiles table, not JWT claims | **Resolved** (ADR 0003, applied) |
| D8 | Environments / plan tier / which Supabase project | Central DB = project icoygxjegprsfnilrolq (reset, Milestone 1 applied). Staging/production split and plan tier still open (project is on the free plan) | Partly resolved |
| D9 | ZPU | Source inspected 2026-12-13: `docs/source-inspection/zpu.md` | **Partly resolved**: pending registry row `ZPU_PENDING`. Source has no updated_at on orders, no line IDs, no cost/tax/discount/currency fields, no returns. Nine owner decisions listed in section 6 of the inspection before any adapter |
| D10 | Inventory snapshot grain | Defer to M4 | Open |
| D11 | USD display FX source/fallback | Define before reporting | Open |
| D12 | Reconciliation tolerance value | No default seeded | Open |
| D13/14 | Documentation errata (cost required, return key, cursor, stale mapping docs) | Update docs | Open |
| D16 | Source migration 010 is a source-DB change | Central migrations use timestamp names | Done in this repo |
| D17 | PII scan test | Add in M3/M4 | Open. Now also covers quarantine payloads (contract shape carries no names/e-mails/phones, but the worker should verify before storing) |
| D18 | Data API exposure of `api` | Owner adds `api` under Project Settings, Data API, Exposed schemas | **Open, owner action.** Cannot be read from SQL; verified only by the real-token test's first request |
| D19 | Real-token test run | Owner runs `scripts/real_token_test.py` locally (publishable key only) | **Open, owner action.** Until then Authentication and RLS stay "Implemented", not "Tested" |
| D20 | Retention for sync_log, sync_batch, quarantine (append-only, no delete path) | Decide a retention period before volumes grow | Open. No value invented |
| D21 | Organization code for PSG is provisional | Confirm or change before production | Open (REVIEWED_FILE_STATUS.md item 8) |
