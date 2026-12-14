# OLAP Explorer screen

Built against System Documentation v1.0 sections 4.5 (FR-20 to FR-27), 4.5.1, 4.6 (FR-28, FR-29), 5.2, 18.7, 19.1,
21.6, 23.6, 23.7 and amendment A1.

## Where it is

| Part | File |
|---|---|
| Page (`/olap-explorer`, `?tab=reports` opens the second tab) | `app/(app)/olap-explorer/page.js` |
| Screen | `components/olap/OlapExplorer.js` |
| Ready-made reports tab (the old Report Center, per 19.1) | `components/olap/ReadyReports.js`, `lib/olapReports.js` |
| Table, pivot, chart, filter picker | `components/olap/ResultTable.js`, `PivotTable.js`, `BarChart.js`, `FilterPicker.js` |
| Query building, drill/roll-up, pivot, CSV, formatting | `lib/olap.js` |
| Demo data engine (browser only) | `lib/olapDemo.js` |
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
requests the screen builds for drill-down, pivot and filter values, and the same refusals.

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
- CSV export of exactly what is on screen, capped at 20,000 rows, with spreadsheet formula protection.
- Nine ready-made reports of 4.5.1: seven run in place, the dice report opens in the Explorer for its two
  organizations and three categories, and stock coverage is shown as not available yet.

## Not done yet

- CSV export does not write an audit log entry (FR-28): there is no audit function for exports in the database yet.
- Report run history (FR-29) is not saved: there is no report-run table yet.
- Saved views (FR-27, "if time allows"), the USD toggle and the "data as of" sync line are not built.
- Stock coverage report needs inventory snapshots and a days-of-inventory measure.
- `api.olap` has to be applied to the live project (D23, D24, D18) before the Warehouse source shows real data.
