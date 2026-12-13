# ADR 0007: the reporting layer (Milestone 5)

Status: **built and tested locally** (2026-12-13). **Not applied** to the central project; it comes after M4 (D23)
and needs its own approval (D24). Rollback: `supabase/rollback/rollback_m5_reporting.sql` (tested).

## What it is
System Documentation 20.7, built from `core` facts only, never from the organizations' databases.

| 20.7 item | Built as | Notes |
|---|---|---|
| `daily_org_channel` | table | day x organization x channel; Completed only |
| `daily_product_sales` | table | day x organization x product x channel; Completed only |
| `daily_returns` | table | day x organization |
| `daily_expenses` | table | day x organization x expense category |
| `daily_adjustments` | view | signed Super Admin corrections per day, organization and measure |
| `v_daily_kpis` | view | one row per day and organization, every headline measure, adjustments included |
| `v_target_vs_actual` | view | monthly target vs actual; a month with no target shows no attainment |
| `v_channel_share_monthly`, `..._company` | views | shares by orders and by net sales; a channel with no sales shows 0%; Unmapped is its own row so shares add to 100% |
| `v_inventory_current` | view | the newest REAL snapshot only; nothing estimated or carried forward; empty until an adapter sends snapshots |
| `v_quarantine` | view | Super Admin only (RLS on the quarantine table) |
| OLAP query function | `api.olap(dimensions, measures, mode, date_from, date_to, filters, limit)` | names only, allow-listed |

The browser reads `api.v_daily_kpis`, `api.v_target_vs_actual`, `api.v_channel_share_monthly`,
`api.v_channel_share_monthly_company`, `api.v_inventory_current` and calls `api.olap`.

## Refresh (22.6)
The loader marks every (organization, fact, date) it changes in `integration.changed_date`.
`reporting.refresh_changed()` (worker only) takes the marks and rebuilds exactly those dates in one transaction, so a
reader never sees a half-built day; a failure restores the marks. `reporting.rebuild_all(org)` rebuilds everything for
one organization (after a backfill or a category remap). Tests prove a full rebuild equals the incremental result.

## Amendment A1 in the reporting layer (approved 2026-12-13)
- Sales summaries carry `costed_lines` and `net_sales_costed_php`. `cogs_php` and `gross_profit_php` are NULL when no
  line of the group has a cost; never 0.
- `cost_coverage_pct` = costed net sales / net sales, next to every cost measure.
- `gross_margin_pct` = gross profit / **costed** net sales, so uncosted revenue neither dilutes nor inflates it.
- KpopHAVEN today: revenue counted, coverage 0%, every cost measure NULL.

## Adjustments
`v_daily_kpis` applies each adjustment to its own measure. A cogs adjustment changes COGS and gross profit. A net
sales adjustment changes net sales and total collected but not gross profit, because a revenue correction says
nothing about its cost. The OLAP function reads lines and therefore excludes adjustments; the KPI views include them.

## OLAP safety (5.2)
- **No caller text becomes SQL.** The caller sends names. Each is looked up in a fixed allow-list:
  - 16 dimensions: the 20.7 list;
  - 14 measures: the 20.7 list plus `cost_coverage_pct` (A1).
  Only the looked-up identifiers and expressions written in the function enter the query. Filter values travel as a
  bound parameter.
- **Limits:** at most 6 dimensions, 1,830 days and 5,000 rows. Truncation is reported.
- **Modes:** group, rollup and cube. Rollup and cube add an `<dimension>_is_total` flag per dimension, so a real
  empty or Unmapped value is never mistaken for a total.
- **Runs with the caller's rights:** `security invoker`, so RLS applies. Inactive users get `NOT_ACTIVE`; anon cannot
  call it.

## Evidence (local)
- `supabase/tests/m5_reporting.sql`: 51 checks on a hand-worked dataset, every expected number derived in comments.
  Covers:
  - injection attempts through measure names, dimension names, filter keys and filter values;
  - access for active, inactive, anon and Super Admin users.
- `scripts/mutation_check_m5.sh`: 19 of 19 deliberate breaks caught.
- `scripts/test_rollback.sh m5`: after rollback every fingerprint equals the post-M4 install; re-applying passes.
- `scripts/e2e_adapters_to_warehouse.py`, now 25 checks. On real adapter output:
  - summaries equal the Completed facts;
  - `v_daily_kpis` net sales equal reconciled loaded net sales on every day;
  - the OLAP rollup total, called as a signed-in Executive, equals the fact total.
- M1 now also checks every `reporting` table, and that `core`/`reporting` functions pin `search_path`.
  `api.olap` was added to M1's allow-list of functions a signed-in user may execute.

## Not built yet
- The Edge Function runner (D4), which will call `load_page` then `refresh_changed`.
- KPIs that need customers (purchasing and returning customers, repeat purchase rate): a customer view comes with the
  BI Analytics screen.
- Admin RPCs (category mapping + `rebuild_all`, FX entry, posting adjustments).
