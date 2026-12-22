# OmniSpace Operations

Central, read-only business intelligence over three independent organizations: ProSportsGear (PSG), KpopHAVEN (KPOP)
and ZPU. Each organization keeps its own Supabase project; OmniSpace copies their sales, returns, stock and expenses
into one warehouse and shows executives one consistent set of figures. OmniSpace never writes back to a store.

Stack: Supabase (PostgreSQL, Auth, Row Level Security) for the central database, a Python loader and SQL bridge run by
GitHub Actions, and a Next.js app on Vercel.

## What the app has

| Portal | Pages |
|---|---|
| Executives | Executive Dashboard, Action Center, Organizations, BI Analytics, OLAP Explorer (with the Report Center tab) |
| Super Admins | System Dashboard (Overview plus the data integration tabs), Action Center, Organizations, BI Analytics, OLAP Explorer, Users & Roles, Activity Logs, Settings |

Navigation and landing pages are in `lib/config.js`. The database enforces every permission on its own (RLS and
checks inside each `api` function); the sidebar is only convenience.

## How data arrives (one ingestion path)

1. `warehouse-sync` (GitHub Actions, scheduled at 7 and 37 minutes past each hour) runs `loader/actions_sync.py`, which
   reads each organization's sync gateway (`source_side/030_omnispace_sync_access.sql`, installed by the
   organization) and loads the staging warehouse under contract v1.3/v1.4.
2. `central-sync` starts when the warehouse sync finishes and copies the new records into the central warehouse
   (`bridge/central_sync.sh`), where `core` facts, `reporting` summaries, reconciliation and the KPI layer live.
3. Super Admins can start the sync from the System Dashboard (Connections & Sync → Sync now, or Automation Workflows). Every
   dispatch runs on `main` and is recorded in Activity Logs (database update 58).

The `sync-runner` Edge Function was retired (its code is removed; [ADR 0010](docs/adr/0010-one-ingestion-path.md)), and
the store push receiver is parked.

Freshness: `api.data_freshness_v1()` (migration 59) gives, per organization, when the sync last ran and, separately,
when new records and new sales last arrived. If a run fails, Super Admins get a "Warehouse sync failed" item in the
Action Center and a notification at the end of that run; it clears when a run succeeds.

## Financial figures

Every financial KPI comes from one calculation layer: `reporting.v_daily_financials` and `api.financial_kpis_v1`
(migration 57) in the database, and `lib/finance.js` on screen. Definitions, policy per organization and targets:
[docs/financial-kpis.md](docs/financial-kpis.md). Figures an organization does not send (KpopHAVEN's costs and returns;
PSG's and KpopHAVEN's expenses) show as not available, never as zero. Targets are only those a Super Admin approves or
an organization sends; system-generated targets are retired by migration 58.

## Security

- Two roles from `app.profiles` (never from the login token): Super Admin and Executive. New accounts start inactive.
- Only the `api` schema is exposed to the browser; `public` stays empty.
- The audit log (`audit.audit_log`) is append-only. It records admin changes, exports, report runs and workflow
  dispatches.
- Two-step verification: Super Admins enrol an authenticator app in Settings → Two-step verification. Switching on
  "Require two-step verification for Super Admin changes" makes every Super Admin change need a verified session; it
  can only be switched on from a verified session, so nobody locks themselves out (migration 58).
- No CSV import of business facts: sales, returns, expenses, targets and stock come only from each organization's own
  system, so central figures always match its books (migration 58).

## Run the tests (disposable local PostgreSQL only)

```bash
export PGHOST=localhost PGPORT=5432 PGUSER=postgres PGPASSWORD=...   # a DISPOSABLE server, never a real project
bash scripts/run_local_tests.sh          # clean install of every migration + all SQL acceptance tests
bash scripts/test_rollback.sh m58        # a migration's rollback restores the exact earlier database (also m57, m40, ...)
bash scripts/prove_failfast.sh           # a broken migration must fail the run
bash scripts/mutation_check_m2.sh        # security breaks, each must be caught
bash scripts/mutation_check_m3.sh        # sync-integrity breaks, each must be caught
python3 scripts/make_live_tests.py       # regenerate supabase/tests/live/*.sql after changing a test
node scripts/test_executive_view.mjs && node scripts/test_finance.mjs && node scripts/test_periods.mjs
node scripts/test_olap_explorer.mjs && node scripts/test_live_refresh.mjs
```

CI (`.github/workflows/ci.yml`) runs all of these on every push.

## Live database and the repository

Not every migration file is on the live central project, and one live migration has no file in
`supabase/migrations`. The current list is in [docs/migration-parity.md](docs/migration-parity.md). A migration is
applied live only with the owner's approval.

## Layout

`app/` and `components/` Next.js pages and screens · `lib/` screen logic (plain JavaScript, tested with node) ·
`supabase/migrations/` central database · `supabase/rollback/` rollbacks · `supabase/tests/` local and `live/`
acceptance tests · `supabase/live_only/` SQL that exists only on the live database · `loader/` and `bridge/`
ingestion · `source_side/` scripts each organization installs · `baseline/` reviewed files (never edit) · `docs/`.

## Rules

Never modify an organization's database from here · no secrets in the repository · nothing is marked tested without an
executed, passing test · live database changes and merges to `main` only with the owner's approval.
