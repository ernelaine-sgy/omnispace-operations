# OLAP Explorer screen

Built against System Documentation v1.0 sections 4.5 (FR-20 to FR-27), 4.5.1, 4.6 (FR-28, FR-29), 5.2, 18.7, 19.1,
20.5, 20.9, 21.6, 23.6, 23.7, 23.12 and amendment A1.

## Where it is

| Part | File |
|---|---|
| Page (`/olap-explorer`, `?tab=reports` opens the second tab) | `app/(app)/olap-explorer/page.js` |
| Screen | `components/olap/OlapExplorer.js` |
| Ready-made reports tab (the old Report Center, per 19.1) | `components/olap/ReadyReports.js`, `lib/olapReports.js` |
| Table, pivot, chart, filter picker | `components/olap/ResultTable.js`, `PivotTable.js`, `BarChart.js`, `FilterPicker.js` |
| Query building, drill/roll-up, pivot, CSV, formatting | `lib/olap.js` |
| Export audit entry and report run history (calls to migration 30) | `lib/olapAudit.js` |
| Demo data engine (browser only): sales and stock | `lib/olapDemo.js` |
| Database side of the export log, run history and stock coverage | `supabase/migrations/20261212000030_olap_reports_history_and_export_audit.sql`, tests `supabase/tests/m7_olap_app.sql`, rollback `supabase/rollback/rollback_m7_olap_app.sql` |
| Tests | `scripts/test_olap_explorer.mjs`, evidence in `docs/evidence/olap_explorer_local_run.txt` |

`/reports` now redirects to `/olap-explorer?tab=reports`, and the sidebar item "Report Center" became "OLAP Explorer"
(Executive and Super Admin, as in 19.1).

## Data source

The screen calls `api.olap` (migration 28) with `supabase.schema("api").rpc("olap", …)`. That function is not applied
to the live central project yet (decisions D23 and D24, and D18 for exposing the `api` schema). Until it is, the
Warehouse source shows a plain notice and offers **Demo data**: made-up sales for three organizations, generated in the
browser and run through a JavaScript copy of `api.olap`. A banner stays on screen while demo data is used and CSV files
are prefixed `DEMO-`.

`scripts/test_olap_explorer.mjs --pg` loads the same demo lines into a throwaway local database built from every
migration and checks that the real `api.olap` and the demo engine return identical rows for 22 requests, including the
requests the screen builds for drill-down, pivot and filter values, and the same refusals. It does the same for stock
coverage: made-up stock snapshots go into the database in place of `reporting.v_stock_coverage`, and the real
`api.stock_coverage` and the demo engine must return identical rows and totals for 14 requests. It also sends the
export log and the run history exactly the arguments the screen builds and checks what gets recorded.

## What it does

- Measures and dimensions from the `api.olap` allow-list only (the test checks the pickers match migration 28).
- Modes: Group, Roll-up (subtotals and grand total), Cube.
- Drill-down on any value with a finer level (time, organization, product, location, channel hierarchies of 18.7),
  with a breadcrumb to roll back up; roll-up button on each dimension; company to organization drill.
- Slice and dice through the filter picker (values come from the warehouse with the other filters applied; changing a
  parent filter clears its children, 5.2).
- Pivot for 2 or 3 dimensions: rows against a chosen column dimension, swap button, subtotals and grand total from a
  CUBE request (never added up in the browser, 21.6).
- Subtotal rows are marked from the `_is_total` flags, labelled "All …", and kept apart from real blanks "(blank)"
  (FR-26). Empty results say so.
- Cost measures follow A1: costed lines only, cost coverage added automatically, "Not tracked" instead of 0.
- CSV export of exactly what is on screen, with spreadsheet formula protection. More than 20,000 rows is refused with
  a request to narrow the view (23.12), never cut short.
- **Every CSV export writes an audit entry first** (FR-28, 23.12), through `api.log_export`: who (the signed-in user),
  what (screen, report code), the query (dates, dimensions, measures, filters, layout, file name) and the row count.
  The exported rows themselves never go into the log. For warehouse data, no entry means no file: if the log cannot be
  written, the download does not happen and the screen says why. Demo files still download, with a note when the entry
  could not be written, because their rows are made up. The database also enforces the `export_row_limit` system
  setting (FR-39), capped at 20,000.
- Nine ready-made reports of 4.5.1, each with its catalog code (RPT-001 to RPT-009, seeded by migration 30): eight run
  in place, and the dice report opens in the Explorer for its two organizations and three categories. A **Scope**
  picker runs any report for all organizations or one.
- **Run history** (FR-29, 23.7): each Run is saved in `app.report_run` before the report runs (who, when, scope,
  dates, currency), then marked Ready with its row count or Failed. A failed run also writes an audit entry with the
  reason. The tab lists the latest 20 runs by anyone, in Manila time. Demo runs are kept in the browser tab only.
- **Stock coverage by product** (RPT-009, 4.5.1, 20.9): organization, then category, then product, with on hand,
  units sold in the last 30 days, days of inventory, out-of-stock and low-stock counts, through `api.stock_coverage`.
  Each organization is read at its own latest snapshot (inventory is never added across dates). Days of inventory of a
  group is total on hand divided by total units sold per day (sum over sum, 21.6), worked out in the database with
  the total row. Click a value to drill down; the breadcrumb rolls back up. Drilling is part of one run, so only the
  Run press is saved in the history.

## Choices made where the System Documentation is silent

- Every active user can read the whole run history, since 23.7 says the history shows who ran what.
- Only failed runs write an audit entry (23.7); a successful run is recorded in the history itself.
- 4.5.1 names two operations for two reports. The catalog keeps the main one: "Roll-up with ratio" is roll-up and
  "Slice and drill-down" is drill-down (the slice is the scope filter).
- Stock coverage groups by organization at every level, because each organization sends its own snapshot date.
- The export log is strict for warehouse data and lenient for demo data (see above).
- Every amount is in PHP, so runs and exports record PHP until the USD toggle is built.

## Not done yet

- Saved views (FR-27, "if time allows"), the USD toggle and the "data as of" sync line are not built.
- The database side is not applied to the live project. `api.olap` needs D23, D24 and D18; the export log, run
  history and stock coverage need migration 30 after that (D26). Until migration 30 is applied, warehouse CSV
  exports are blocked with a message (no log, no file), runs are not saved and stock coverage says it is not
  installed. The demo data shows all three working.
- Stock coverage shows rows only once an organization sends inventory snapshots.
