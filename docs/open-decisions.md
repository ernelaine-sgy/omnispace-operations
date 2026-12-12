# Open decisions (from the Milestone 0 plan)
| ID | Issue | Recommendation | Status |
|---|---|---|---|
| D1 | fact_returns grain | Line grain; key (org_key, source_return_id, source_return_line_id) | Awaiting approval |
| D2 | Sales key | source_order_line_id primary; (order, line_no) secondary unique | Awaiting approval |
| D3 | Adapter transport/auth (reader role is NOLOGIN) | Spike a dedicated LOGIN role vs Data API in staging | **Open, blocks M3** |
| D4 | Sync runtime | Python worker + DB queue; pg_cron only enqueues | Open |
| D5 | Composite per-entity cursor table | integration.entity_cursor | Awaiting approval |
| D6 | Batch reversal needs row history | Decide in M4 before facts | Open |
| D7 | Role source of truth | Profiles table, not JWT claims | **Resolved** (ADR 0003, applied) |
| D8 | Environments / plan tier / which Supabase project | Central DB = project icoygxjegprsfnilrolq (reset, Milestone 1 applied). Staging/production split and plan tier still open (project is on the free plan) | Partly resolved |
| D9 | ZPU | Not seeded; inspect separately | Open |
| D10 | Inventory snapshot grain | Defer to M4 | Open |
| D11 | USD display FX source/fallback | Define before reporting | Open |
| D12 | Reconciliation tolerance value | No default seeded | Open |
| D13/14 | Documentation errata (cost required, return key, cursor, stale mapping docs) | Update docs | Open |
| D16 | Source migration 010 is a source-DB change | Central migrations use timestamp names | Done in this repo |
| D17 | PII scan test | Add in M3/M4 | Open |
