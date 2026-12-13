# ADR 0006: the warehouse (Milestone 4)

Status: **built and tested locally** (2026-12-13). **Not applied** to the central Supabase project; that needs the
owner's approval (migrations 21 to 25). Deployment plan, live checks and tested rollback:
`docs/deployment/m4_deployment_plan.md`.

## Where the design comes from
The owner's System Documentation v1.0 already specifies the warehouse: section 18 (galaxy schema, snowflaked product,
location, payment and expense hierarchies), 20.2 to 20.6 (data dictionary), 22.4 (grains and uniqueness tests) and
22.6 (pipeline order, idempotency, data-quality checks). This milestone builds that design. Those sections close:

| Decision | Closed by | Built as |
|---|---|---|
| D1 returns grain | 22.4: one row per returned line | `core.fact_returns`, unique `(org_key, source_return_line_id)` |
| D2 sales key | 22.4: org + source_order_id + line_no | `core.fact_sales_line`, unique on that **and** on `(org_key, source_order_line_id)` |
| D10 inventory grain | 22.4: one row per product per day | `core.fact_inventory_snapshot`, primary key `(org_key, date_key, product_key)` |
| D12 tolerance | 22.6: PHP 1.00 | setting `reconciliation_tolerance_php = 1.00` |
| D20 retention (raw only) | 22.13: raw records 30 days | setting `raw_retention_days = 30`, `integration.purge_raw_records()` |

## Where contract v1.3 wins over section 20
The owner chose contract v1.3 over section 20.8, so the warehouse accepts what the approved adapters send:
- **Order status has four values** (Pending, Processing, Completed, Cancelled). Sales measures count Completed only (20.7).
- **Returns are keyed by the v1.3 return line ID**, still one row per returned line.
- **A missing channel loads under an Unmapped channel** (v1.3 `channel_type` note, and 7.4). Both approved stores send no channel today.
- **Missing cost (D22, below).**

## D22: sale lines without cost (deliberate departure from 22.13 decision 1)
22.13 says a sale line without cost is rejected. KpopHAVEN records no cost at all and v1.3 allows `cost_basis =
not_tracked`, so following 22.13 would load **zero** KpopHAVEN sales. The owner delegated this choice. Decision:
- lines without cost **load**, with `unit_cost`, `cogs` and `gross_profit` **NULL, never 0**;
- COGS, gross profit and margin are computed only over lines that have a cost, so margins are never inflated;
- one setting, `require_unit_cost`, restores the 22.13 rule exactly: such lines go to quarantine with `COST_REQUIRED`.
The question about cost is in both organizations' requirements documents; their answers change data, not structure.
The documentation change is written as amendment **A1** in `docs/system-documentation-amendments.md` (with A2 for
status/returns key and A3 for the Unmapped channel), approved by the owner on 2026-12-13. A1 also binds the reporting layer:
cost measures are never computed with a cost of 0 and always show their cost coverage.

## How a page loads (`integration.load_page(batch_id, page)`, worker only)
For each record, in its own subtransaction: validate the v1.3 shape -> merge dimensions on business keys -> upsert the
fact on its grain key -> or quarantine with reason codes. Valid rows load even when others are rejected.
- **Corrections:** a record replaces the stored one only when its `source_updated_at` is the same or newer.
- **Tombstones** (`is_deleted`) remove the sale or return line; a deleted product is deactivated, never removed.
- **Unknown members** (customer, city, payment method, brand, subcategory) and **Unmapped** (category, channel,
  expense group) mean no fact key is ever empty (22.4). New payment methods and expense categories wait under
  Unknown / Unmapped for the Super Admin to classify; no taxonomy is invented.
- **Late products:** a sale for a product not yet loaded creates an inactive placeholder that the product record later overwrites.
- **Order match:** a return whose sale line is not in the warehouse is quarantined (`ORDER_NOT_FOUND`).
- **Dates:** order dates are Manila calendar dates; dates outside `dim_date` (2024 to 2028, 20.2) are quarantined.
- **FX:** PHP is 1; other currencies use the rate of the date or the latest earlier one (20.9), else `FX_RATE_MISSING`.
- **Arithmetic** is done by generated columns: net = gross - discount, total = net + tax + shipping, gross profit =
  net - cogs, by construction.
- **Reconciliation** after each page: Completed lines and net sales per Manila day versus the store's own control totals,
  within the tolerance: `match`, `mismatch` or `no_control_total`.

## Evidence (local)
`docs/evidence/m4_warehouse_local_run.txt`:
- `supabase/tests/m4_warehouse.sql`: 49 checks;
- `scripts/mutation_check_m4.sh`: 19 of 19 deliberate breaks caught;
- M1 to M3 unchanged;
- `scripts/e2e_adapters_to_warehouse.py`: 19 of 19. It builds both stores from the approved baseline, pages through
  their real adapters (page size 137), and loads every page:
  - **KpopHAVEN:** 933 of 933 lines loaded (cost NULL), all 94 days reconcile exactly.
  - **ProSportsGear:** 729 lines loaded and 2 returns. 81 synthetic test orders dated 2000-01-03 were quarantined as
    out of range.
  - ProSportsGear reconciles on all 38 days: 28 match exactly. On the other 10, the difference equals, to the centavo
    and the line, the 19 Completed lines its adapter withholds (`DISCOUNT_ALLOCATION_REFUSED`) but still counts in its
    control totals. That is the reconciliation surfacing a real gap, as designed.
  - A full replay changes nothing.

## Not built yet
- Reporting layer (20.7 daily summaries, views, the OLAP function).
- The Edge Function runner (D4).
- Super Admin RPCs for category mapping, FX entry and adjustments.
- Inventory snapshots (adapters return `PT501` until the stores decide how stock history is kept).
