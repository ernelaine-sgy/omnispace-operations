# OmniSpace warehouse loader

Pulls sales data from each store's OmniSpace gateway (the `030` scripts: `omnispace_sync.meta()` and
`omnispace_sync.get_page()`), checks every record against contract v1.3, and loads it into warehouse tables
kept separate per organization (KPOP, ZPU, PSG). After each sync it compares the loaded completed order lines
with the store's own daily control totals and reports any date that does not match.

## What it does

- **Signs in** to each store's Supabase project as that store's sync user, with the store's **publishable key**.
  It refuses a `sb_secret_…` or `service_role` key and refuses plain `http` addresses.
- **Checks meta first**: the store must say it is the organization you configured and contract version 1.3,
  otherwise nothing is loaded.
- **Pages incrementally** per entity by `(source_updated_at, key)`, starting 15 minutes before the last
  watermark so late commits are picked up. One window end is used for every entity in a run.
- **Validates** every page (count, order, cursor, window, duplicates) and every record (contract schema,
  organization, discount above gross, personal data, dates outside the calendar). A bad page stops that entity
  without moving its watermark; the next run resumes from the last good page. A bad record goes to
  `omnispace_wh.quarantine` with its reasons, and the rest of the page still loads.
- **Upserts idempotently**: a record replaces the stored one only when its `source_updated_at` is the same or
  newer. Deletions arrive as tombstones and are kept with `is_deleted = true`.
- **Keeps every raw page** in `omnispace_wh.raw_page`, so the warehouse can be rebuilt without calling the store.
- **Reconciles** completed, non-deleted lines by Manila date against `control_totals` (tolerance PHP 1.00, line
  counts must match) and writes the result to `omnispace_wh.reconciliation`, with history. Lines a store
  counts in its control totals but does not send (withheld lines) are added back, see "Withheld lines".
- **Discards an expired window**: when a store answers `WINDOW_EXPIRED` (HTTP 410, KpopHAVEN's adapter 3.3 after
  its seven-day retention), the loader closes that batch as failed, never keeps the window's end as a checkpoint,
  and reads one fresh window from the last checkpoint in the same run. If that one expires too, the run fails
  and the next run starts fresh again; it never retries the expired window.
- One loader at a time per organization (a second one is refused).

## Setup

Python 3.11 or later and PostgreSQL 14 or later for the warehouse.

```
python3 -m pip install -r requirements.txt
```

Create the warehouse tables (schema `omnispace_wh`; safe to run again):

```
python3 -m omnispace_loader init-warehouse
```

On Supabase, use `sql/001_warehouse_supabase.sql` instead: the same tables with RLS on and no access for
`anon` or `authenticated`. It is already applied on omnispace-demo-orgs (migration
`omnispace_wh_warehouse_tables`). Connect the loader there with a database role that owns or is granted these
tables, never through the Data API. Undo: `drop schema omnispace_wh cascade;`.

`sql/002_withheld_lines.sql` (loader 0.2.0) adds the table for withheld-line totals and two columns to the
reconciliation tables. `init-warehouse` applies it; on an existing warehouse, apply it once by hand (safe to run
again, RLS on, no access for `anon` or `authenticated`; undo is at the top of the file). Until it is applied the
loader works as before: it still uses withheld figures carried on control-total records, but cannot
import an export or show withheld figures in the reconciliation tables.

Each store must have installed its `010`, `020` and `030` scripts and created its sync user in the allow-list.

## Environment variables

Credentials are read only from environment variables. Nothing secret is written to files or logs.

| Variable | Needed | Meaning |
|---|---|---|
| `OMNISPACE_WAREHOUSE_DSN` | yes | Connection string for the warehouse database |
| `OMNISPACE_ORGS` | no | Organizations to sync, default `KPOP,ZPU,PSG` |
| `OMNISPACE_<ORG>_URL` | per org | The store's Supabase project URL, `https://…supabase.co` |
| `OMNISPACE_<ORG>_PUBLISHABLE_KEY` | per org | The store's publishable (or legacy anon) key, never a secret key |
| `OMNISPACE_<ORG>_SYNC_EMAIL` | per org | Email of the store's OmniSpace sync user |
| `OMNISPACE_<ORG>_SYNC_PASSWORD` | per org | That user's password |
| `OMNISPACE_PAGE_LIMIT` | no | Rows per page, 1 to 1000, default 500 |
| `OMNISPACE_OVERLAP_MINUTES` | no | How far before the last watermark each sync starts, default 15 |
| `OMNISPACE_INITIAL_SINCE` | no | Start of the first sync, default `2000-01-01T00:00:00.000Z` |
| `OMNISPACE_RECON_TOLERANCE` | no | Allowed net-sales difference per day in PHP, default `1.00` |
| `OMNISPACE_CALENDAR_START` | no | Earliest date accepted, default `2020-01-01` |
| `OMNISPACE_CALENDAR_DAYS_AHEAD` | no | Days after today accepted, default 1 |
| `OMNISPACE_HTTP_RETRIES` / `OMNISPACE_HTTP_BACKOFF` | no | Retries on 429/5xx/network errors, default 3 and 1.0 s |

`<ORG>` is the organization code, for example `OMNISPACE_KPOP_URL`. When the loader runs on the hub, keep the
sync passwords in Supabase Vault or the host's secret store and set them as environment variables at run time.

## How to run

```
python3 -m omnispace_loader check --org KPOP      # read-only: meta plus 5 rows of each entity, loads nothing
python3 -m omnispace_loader sync                  # all configured orgs (add --org KPOP for one)
python3 -m omnispace_loader report                # last run, open differences, quarantine counts
python3 -m omnispace_loader reconcile --org KPOP  # recompute reconciliation from the warehouse only
python3 -m omnispace_loader replay-window --org KPOP --entity order_lines --since 2026-12-01T00:00:00.000Z
python3 -m omnispace_loader replay-raw --org KPOP --entity order_lines   # rebuild from stored pages, no network

python3 -m omnispace_loader import-withheld --org KPOP --file kpop_withheld.csv   # see "Withheld lines"
```

Exit codes: `0` all good, `2` loaded but something needs a look (a reconciliation difference or quarantined
records), `1` a run failed. Schedule `sync` hourly; run a `replay-window` over the last few days now and then
to pick up changes a store could not timestamp (see the test report).

## Withheld lines

KpopHAVEN's adapter (3.2 and later) withholds some lines from `order_lines`, for example a line whose discount
cannot be split, but still counts them in its daily `control_totals`. Without them every such date would show a
difference. The loader adds them back per date, from either source (the first one wins):

1. Optional fields on the control-total record itself: `withheld_lines` (whole number, not more than
   `order_lines`) and `withheld_net_sales` (money, two decimals). A record with malformed values is quarantined.
2. A per-date export from the store, loaded with `import-withheld`. Each import replaces that organization's
   earlier one and reconciles again; a malformed file is refused whole and changes nothing.

The export is a CSV with the header `control_date,withheld_lines,withheld_net_sales`. On KpopHAVEN's side the
store owner runs, right after `publish_all()` with nothing queued, in one repeatable-read transaction:

```
begin isolation level repeatable read;
\copy (select control_date, count(*) as withheld_lines, sum(control_net_amount) as withheld_net_sales from omnispace_api.v_withheld where counted_in_control group by control_date order by control_date) to 'kpop_withheld.csv' with (format csv, header)
commit;
```

The file holds daily figures only. Keep it out of this public repository and delete it after the import. The
reconciliation table shows `withheld_lines` and `withheld_net_sales` for each date, so a match is store =
warehouse + withheld.

## Running on GitHub Actions (no computer needed)

`.github/workflows/warehouse-sync.yml` runs `loader/actions_sync.py sync` twice an hour (at :07 and :37 UTC, because GitHub drops some scheduled runs) on GitHub's
servers. It does nothing on the schedule until the repository variable `OMNISPACE_SYNC_ENABLED` is `true`; a
manual run (Actions > warehouse-sync > Run workflow) works either way and can be a read-only `check`.

Add in Settings > Secrets and variables > Actions:

| Kind | Name | Value |
|---|---|---|
| Secret | `OMNISPACE_WAREHOUSE_DSN` | Supabase Session pooler connection string of the warehouse project (port 5432). GitHub's runners have no IPv6, so the direct connection does not work there. |
| Secret | `OMNISPACE_ZPU_URL`, `OMNISPACE_ZPU_PUBLISHABLE_KEY`, `OMNISPACE_ZPU_SYNC_EMAIL`, `OMNISPACE_ZPU_SYNC_PASSWORD` | As in the table above. KPOP and PSG use the same names with their code. |
| Variable | `OMNISPACE_ORGS` | Default `ZPU` |
| Variable | `OMNISPACE_INITIAL_SINCE` | First-load start, default `2026-11-30T16:00:00.000Z` (1 Dec 00:00 Manila). Used only while an org has no watermark yet. |
| Variable | `OMNISPACE_SYNC_ENABLED` | `true` starts the hourly runs |
| Variable | `OMNISPACE_MAX_DB_MB` | A sync loads nothing once the warehouse database is this many MB, default `400`, so part of the free plan's 500 MB stays free |
| Variable | `OMNISPACE_FULL_LOGS` | `true` shows the loader's full output; honoured only in a private repository |

The wrapper lists missing settings by name and stops before connecting. In a public repository anyone can
read the job log, so by default it prints only each organization's run status and each entity's batch status:
no row counts, sales figures, dates, record contents, hosts or connection strings. A run that loaded but needs a
look (loader exit code 2) shows a warning and stays green; a failed run turns red. Run `report` from a computer
that can reach the warehouse for the details. `tests/test_actions_sync.py` checks all of this against a made-up
store and a throwaway database, and runs in `.github/workflows/loader-tests.yml` on every push that touches the
loader.

## Tests

`tests/run_loader_tests.py` builds a local K-POP HAVEN PH store from its schema and scripts with made-up data,
a second made-up store for faults, and local warehouse databases, then checks the loader end to end.
`tests/run_mutants.py` breaks the loader on purpose to show the tests notice. Neither touches any real project.
See `TEST_REPORT.md`.
