# Open decisions (from the Milestone 0 plan)
| ID | Issue | Recommendation | Status |
|---|---|---|---|
| D1 | fact_returns grain | One row per returned line | **Closed** by System Documentation 22.4; built keyed on the v1.3 return line ID (ADR 0006) |
| D2 | Sales key | org + source_order_id + line_no (22.4); also unique on source_order_line_id | **Closed** by 22.4 (ADR 0006) |
| D3 | Adapter transport/auth (reader role is NOLOGIN) | HTTPS Data API with the organization's publishable key + a dedicated sync user on an allow-list; password in OmniSpace Vault; gateway script `source_side/030_omnispace_sync_access.sql` (ADR 0005) | **Decided** by System Documentation v1.0 section 22.5 (2026-12-13). Gateway built and tested locally (43/43 per store, 11/11 mutations caught; ProSportsGear's nine public catalog tables stay readable to any signed-in user, by its own policy). Not yet installed in any organization project; first real HTTPS call still to be recorded |
| D4 | Sync runtime | pg_cron every 5 min -> Edge Function `sync-runner`; every statement as omnispace_worker (SET LOCAL ROLE); password in Vault | **Decided** by System Documentation v1.0; **built and tested locally** (ADR 0008): M6 SQL 49/49, 17/17 breaks caught; runner 37/37 over HTTP against the real gateways. Not deployed (D25) |
| D5 | Composite per-entity cursor table | integration.entity_cursor | **Resolved**: built as `integration.sync_checkpoint` on the owner's instruction of 2026-12-13 (ADR 0004) |
| D6 | Batch reversal needs row history | Decide in M4 before facts | Open |
| D7 | Role source of truth | Profiles table, not JWT claims | **Resolved** (ADR 0003, applied) |
| D8 | Environments / plan tier / which Supabase project | Central DB = project icoygxjegprsfnilrolq (reset, Milestone 1 applied). Staging/production split and plan tier still open (project is on the free plan) | Partly resolved |
| D9 | ZPU | Source inspected 2026-12-13: `docs/source-inspection/zpu.md` | **Partly resolved**: pending registry row `ZPU_PENDING`. Source has no updated_at on orders, no line IDs, no cost/tax/discount/currency fields, no returns. Nine owner decisions listed in section 6 of the inspection before any adapter |
| D10 | Inventory snapshot grain | One row per product per day | **Closed** by 22.4; table built. Adapters return PT501 for inventory until the stores decide how stock history is kept |
| D11 | USD display FX source/fallback | Define before reporting | Open |
| D12 | Reconciliation tolerance value | PHP 1.00 | **Closed** by 22.6; seeded by migration 21 |
| D13/14 | Documentation errata (cost required, return key, cursor, stale mapping docs) | Update docs | Open |
| D16 | Source migration 010 is a source-DB change | Central migrations use timestamp names | Done in this repo |
| D17 | PII scan test | Add in M3/M4 | Open. Now also covers quarantine payloads (contract shape carries no names/e-mails/phones, but the worker should verify before storing) |
| D18 | Data API exposure of `api` | Owner adds `api` under Project Settings, Data API, Exposed schemas | **Open, owner action.** Cannot be read from SQL; verified only by the real-token test's first request |
| D19 | Real-token test run | Owner runs `scripts/real_token_test.py` locally (publishable key only) | **Open, owner action.** Until then Authentication and RLS stay "Implemented", not "Tested" |
| D20 | Retention for sync_log, sync_batch, quarantine (append-only, no delete path) | Decide a retention period before volumes grow | Open. No value invented. Raw records: 30 days (22.13), seeded by migration 21 |
| D21 | Organization code for PSG is provisional | Confirm or change before production | **Decided**: ProGear PH confirmed PSG in its responses of 2026-12-13 |
| D22 | Sale lines without cost (22.13 says reject; KpopHAVEN has no cost) | Load with cost NULL, never 0; margins only over costed lines; setting require_unit_cost=true restores 22.13 | **Decided** 2026-12-13 (owner delegated the choice). ADR 0006. Documentation amendment A1 **approved** by the owner 2026-12-13 (A2, A3 approved too) |
| D23 | Apply migrations 21-25 (warehouse) to the central project | Owner approval of `docs/deployment/m4_deployment_plan.md` | **Open, owner action.** Built and tested locally; rollback tested |
| D24 | Apply migrations 26-28 (reporting layer) to the central project, after D23 | Owner approval | **Open, owner action.** Built and tested locally; rollback tested (`scripts/test_rollback.sh m5`) |
| D25 | Deploy M6 (migration 29, Edge Function, pg_cron schedule), after D23 and D24 | Owner approval of `docs/deployment/m6_deployment_plan.md` | **Open, owner action.** Built and tested locally; rollback tested |
| D26 | Deploy M7 (migration 30 `api.admin_connection_overview` + the Dashboard and Data Integration screens), after D18 and D23-D25 | Owner approval of `docs/deployment/m7_deployment_plan.md` | **Open, owner action.** Built and tested locally (M7 SQL 18/18, 5/5 breaks caught, rollback tested; UI 57 checks in Chromium) |
| D27 | Organization responses of 2026-12-13 (verification in the shared doc "Verification of organization responses") | Owner decisions: one net-sales definition; when a ProGear return counts; K-POP HAVEN PH development data; KPOP returns; ZPU estimated cost; ZPU "Out for delivery" | **Open, owner action.** ProGear must submit its final schema (tasks P1-P11); KPOP sent a new 010 v2 for review (local 36/36); ZPU must send a current schema |
