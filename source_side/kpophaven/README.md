# OmniSpace package for K-POP HAVEN PH (13 December 2026)

Thank you for the final schema, the data dictionary and the response document. This package answers your two
requests: the integration contract and the change-tracking script. **Nothing in it has been run in your project.
Please review it; run nothing until you and the OmniSpace owner agree.**

## What is inside

| File | What it is |
|---|---|
| `OmniSpace Integration Contract v1.3.pdf` | The contract in plain language (12 pages). Appendix A is a proposed mapping of your final schema, for your confirmation. |
| `contract/omnispace-contract-v1.3.schema.json`, `contract/test_contract_v1_3.py` | The binding contract files (schema revision 1.3-rev1; 161 checks). Where the PDF and these differ, these decide. |
| `010_kpop_change_tracking.sql` | **Version 2**, written for your final schema. Adds `omnispace_updated_at` plus triggers to nine tables and a deletion log. Additive and reversible. |
| `010_kpop_change_tracking_rollback.sql` | Removes exactly what version 2 adds. |
| `tests/` | The local test we ran (36 checks), with local-only Supabase stubs and fictional fixture rows. |
| `old/010_kpop_change_tracking_v1_for_old_schema.sql` | The earlier script, included only so the test can show it no longer fits. Do not run it. |

## Why a version 2

The earlier `010_kpop_change_tracking.sql` was written for your old schema (`orders.order_date`, `orders.order_no`,
`order_items.id`). On your final schema it stops at its first update with `column "order_date" does not exist`.
Being one transaction, it leaves nothing behind. Version 2 replaces it.

## What version 2 changes in your database

- **One new column**, `omnispace_updated_at timestamptz not null default now()`, on these nine tables: `orders`,
  `order_items`, `products`, `product_variants`, `categories`, `artists`, `inventory`, `claims`, `refunds`.
- **A BEFORE INSERT OR UPDATE trigger** on each of those tables keeps the column current.
- **A deletion log**, `omnispace_api.deleted_row`:
  - AFTER DELETE triggers on six tables write to it.
  - Your routines contain no DELETE today, so the log only makes a manual deletion visible.
  - RLS is on, and no API role can read it.
- **Two paging indexes.**
- **Unchanged:** every existing column, value, constraint, policy, grant, function and your `catalog_attachment_guard`
  trigger. Your routines copy orders into `public.orders%rowtype` and name their columns on insert, so they absorb the
  new column.
- **Backfill uses real times where your schema has them:**
  - **Orders:** the last order event.
  - **Order lines:** their order's time.
  - **Claims and refunds:** their latest recorded time.
  - **Everything else:** the time the script runs.

## Tested locally (PostgreSQL 16, never your project): 36 of 36 checks passed

- Your schema builds and matches your dictionary: 60 tables, 6 views, 114 routines, 39 policies.
- The old script fails, and its failure leaves nothing behind.
- Version 2 applies cleanly, a second run changes nothing, and constraints, policies and grants are unchanged.
- The backfill and the triggers behave as described.
- Your foreign keys still block deleting a sold variant.
- The rollback returns every catalog fingerprint to the original, and your data is untouched.
- Four deliberately broken versions of the script were each caught by the tests.

To repeat the test on your own machine (a disposable local PostgreSQL only):
`bash tests/run_010_kpop_v2_tests.sh KPOP_HAVEN_PH_FINAL_SCHEMA.sql <socket_dir> <port>`

## One defect in your schema export

`KPOP_HAVEN_PH_FINAL_SCHEMA.sql` does not run as submitted. Its two statements
`REVOKE ALL PRIVILEGES ON SEQUENCE "kph_private"."audit_log" …` and
`… ON SEQUENCE "kph_private"."development_expiry_runs" …` name tables, not sequences, so PostgreSQL stops at line 4894.
Please correct the export; the sequences `audit_log_id_seq` and `development_expiry_runs_id_seq` are already handled on
the next lines. Our test removes only those two lines from its local copy.

## What we need from you

1. **Status mapping (Appendix A).** Your answers mention "awaiting payment", "delivered", "pickup completed" and
   "unclaimed". `fulfillment_state` has none of these values. Please confirm the mapping in Appendix A, and say how an
   unclaimed pickup ends: cancelled, or another state.
2. **Channel.** Confirm that `orders.walk_in = true` means a walk-in (in-store) sale and `false` means a website order.
3. **Customer reference.** May `orders.customer_id` (a UUID) be sent as the opaque customer key? If not, it is sent as
   null.
4. **Returns.** Claims have no lines, and refunds belong to payment events. Can a returned order line (order, variant,
   quantity, refund amount) be identified? Until it can, returns are declared unsupported.
5. **Development data.** All current rows are `report_origin = 'development'`. The OmniSpace owner will decide whether
   they are sent, labelled as demonstration data. Please confirm that `report_origin` is set on every order.
6. **Data volume.** How many orders exist today, and over which dates?
7. **Corrected schema export** (the defect above).

Questions go to the OmniSpace project owner.
