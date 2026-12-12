# ADR 0002 — The Supabase project chosen for the central database is not empty
On 2026-12-13, before applying anything, `list_migrations` on project `icoygxjegprsfnilrolq` returned 13 existing migrations
(`warehouse_01a…` through `api_01_analytics_functions`, dated 2026-11-28 to 2026-12-05). Schemas found:

| Schema | Tables | Notes |
|---|---|---|
| app | 6 (audit_log, org_connection, profiles, report_catalog, report_run, system_settings) | collides with this repo's `app.system_settings` and `audit` design |
| core | 25 (dim_*, fact_sales_line, fact_returns, fact_inventory_snapshot, fact_expenses, fact_targets, fact_adjustment, fx_rate …) | ~354k rows; includes facts whose grain is not yet approved here |
| reporting | 5 tables + 5 views | ~58k rows |
| staging | 2 (raw_record, sync_batch) | |
| public | 0 tables, 2 views | |

**Decision: nothing from this repository was applied to that project.** Migration 2 revokes access on `app`, `core` and
`reporting` from anon/authenticated and could break the existing system; migration 3 would fail on the `app.system_settings`
name collision. An earlier statement in the planning conversation that the project was "empty" was wrong: only the `public`
schema had been listed.

Options (tracked as D8): (a) reconcile this repo with the existing schema as a new baseline; (b) create a fresh Supabase
project for this repo; (c) treat the existing project as a prior prototype and migrate selectively. Needs the owner's decision.
