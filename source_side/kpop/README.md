# KpopHAVEN PH store patches

## Patch 040 (stock received for the Suppliers tab)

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

Not covered by 040: returns (see patch 041) and product costs (the store has no cost field; OmniSpace shows cost as
not sent).

## Patch 041 (refunds sent as returns)

KpopHAVEN's link sent an empty `returns` entity, while the store holds completed refunds. Every refund so far pays
back the whole total of a completed order and is recorded as a customer return, so patch 041 sends each one as a
return of every line of that order, at the line's merchandise value after its discount share. The shipping fee the
refund also paid back is left out, since OmniSpace counts shipping as other operating revenue. A partial refund or a
refund on an unfinished order is not sent; it shows in `omnispace_api.v_withheld` with the reason. Restocked is left
empty because the store records no stock coming back.

Applied to the live store on 22 Dec 2026 (07:42 Manila) at the owner's request: 75 refunds, 153 return lines,
236 units, PHP 274,300.00 of merchandise (plus PHP 1,980.00 shipping not counted), nothing withheld.

1. Run `041_kpop_returns_from_refunds.sql` in the store's SQL editor (one transaction).
2. The next OmniSpace warehouse sync copies the returns. Then turn on "sends returns" for KpopHAVEN in OmniSpace
   (Financial governance, or `api.admin_set_financial_policy('KPOP', '{"sends_returns": true}')`) so net sales are
   shown after returns.
3. Undo: turn "sends returns" off in OmniSpace, then run `041_kpop_returns_from_refunds_rollback.sql`.

Test locally: `createdb kpop041 && cd tests && psql -v ON_ERROR_STOP=1 -d kpop041 -f test_041.sql` (12 checks).

A refund row deleted outright is not taken back automatically (the contract needs the order and product on a
deletion); set its state instead, or remove it in OmniSpace.

## Patch 042 (sales without VAT)

Every store charges 12% VAT, and OmniSpace shows sales without it. ZPU and ProSportsGear already send prices without
VAT and the VAT separately; KpopHAVEN sent its VAT-inclusive prices with tax 0, so its sales looked about 12% higher.
Patch 042 sends each line's price and discount without VAT and the VAT as `tax_amount` (they add back to the amount
paid, to the centavo), returns refund the value without VAT with the VAT as `tax_refunded`, and control totals add up
the lines without VAT. `meta()` says `tax_basis` `inclusive` with `tax_rate` `0.12`, like ZPU; the contract requires
the rate whenever the basis is inclusive. Shipping fees are unchanged.

Applied to the live store on 22 Dec 2026 (08:39 Manila) at the owner's request. OmniSpace now shows KpopHAVEN's net
sales as PHP 8,851,696.45 before returns and PHP 8,606,785.78 after PHP 244,910.67 of returns, with PHP 1,062,203.55
of VAT; the same day KpopHAVEN's "prices include VAT" setting was turned on and its targets were divided by 1.12.

Because every line is re-stamped, the next OmniSpace syncs reload all of KpopHAVEN's sales (about 25 minutes each)
until their read point passes the patch time; after that, syncs are short again.

Undo: `042_kpop_sales_without_vat_rollback.sql` (re-stamps so OmniSpace takes the VAT-inclusive figures back); then
multiply KpopHAVEN's targets back by 1.12 and turn "prices include VAT" off in OmniSpace. Patch 050 is built on 042's
`v_order_lines`, so roll 050 back first; 042's rollback rebuilds `v_order_lines` without customer codes.

Test locally: `createdb kpop042 && cd tests && psql -v ON_ERROR_STOP=1 -d kpop042 -f test_042.sql` (10 checks).

## Patch 050 (customer codes and masked names)

KpopHAVEN's link sent no customer code, so OmniSpace counted all its sales as walk-in or unknown and could not list its
top customers. Patch 050 sends each order's customer as `KPH-CUST-` plus the customer's id (an opaque code), and the
customer's name masked in the store's own database before it leaves: the first letter of each word, then one star per
remaining letter (at most nine), at most five words, for example `E******** S*`. The real name, e-mail and phone never
leave the store. Orders without a customer send neither. Needs OmniSpace database update 62.

1. Run `050_kpop_customer_ref_and_masked_names.sql` in the store's SQL editor (one transaction).
2. OmniSpace re-reads KpopHAVEN's order lines once (warehouse-sync, command `replay`), so earlier lines get their customer.
3. Undo: `050_kpop_customer_ref_and_masked_names_rollback.sql`.

Test locally: `createdb kpop050 && cd tests && psql -v ON_ERROR_STOP=1 -d kpop050 -f test_050.sql` (17 checks).
A changed customer name reaches OmniSpace on that customer's next order or the next replay.

## Patch 051 (city and province)

Sends each sale line's city and province, never the street (see the header of `051_kpop_customer_city_province.sql` for where they come from).
Run `051_kpop_customer_city_province.sql` in the store's SQL editor after 050, then OmniSpace re-reads the store's order lines once.
Undo: `051_kpop_customer_city_province_rollback.sql`. Test locally: `createdb t051 && cd tests && psql -v ON_ERROR_STOP=1 -d t051 -f test_051.sql`.
