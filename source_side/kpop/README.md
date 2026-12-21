# KpopHAVEN PH store: patch 040 (stock received for the Suppliers tab)

KpopHAVEN's store link sends an empty Contract v1.4 `v14_purchase_receipts` entity, so OmniSpace has no supplier
deliveries for KpopHAVEN. The store keeps no purchase orders, but it records every stock-in as an inventory movement
(no order, no return claim, units added) and each product names its supplier. Patch 040 sends those movements as
received lines from the product's supplier.

Who runs it: KpopHAVEN's database owner, in the store's own Supabase project. OmniSpace does not change another
organization's database.

1. Run `040_kpop_v14_purchase_receipts.sql` in the store's SQL editor (one transaction).
2. The next OmniSpace warehouse sync copies the lines (loader/sync_v14.py reads `omnispace_sync.get_v14_page`).
3. Undo: `040_kpop_v14_purchase_receipts_rollback.sql`.

Test locally: `createdb kpop040 && cd tests && psql -v ON_ERROR_STOP=1 -d kpop040 -f test_040.sql` (10 checks).

Until the patch runs, OmniSpace's Suppliers tab shows the stock KpopHAVEN added (from its inventory movements,
which it already sends) and says that supplier deliveries are not recorded.

Not covered here: returns (the store's refunds are money-only, with no products or quantities) and product costs
(the store has no cost field). OmniSpace shows those as not sent.
