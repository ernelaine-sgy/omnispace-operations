# ZPU Computers PH: source inspection (D9), 2026-12-13

Read-only inspection of the SQL files supplied by the project owner (copied, with checksums, to `zpu_sql/`).
No adapter has been built, nothing was changed in any database, and ZPU stays `pending` in the registry.
Every statement below was checked against `zpu_sql/01_schema.sql` and by loading `setup_all.sql` into a
disposable local PostgreSQL 16 (with Supabase Auth stubs), which was dropped afterwards.

## 1. The files
| File | What it is |
|---|---|
| `01_schema.sql` | Full current schema; header says "UPDATED 2026-12-09 to match the live database" |
| `02_seed_products.sql` | 548 products (49 brands, 3 storefront categories, prices 120 to 219,990) |
| `03_seed_suppliers.sql` | 49 suppliers (one per brand; contact data looks fictional) |
| `setup_all.sql` | Exactly 01 + 02 + 03 (only two blank lines differ) |
| `04_migration_original_to_current.sql` | Upgrade from an older version; its header says "NOT TESTED on a real database" |
| `00_export_everything.sql` | Read-only query that dumps functions, triggers, policies, views, indexes and FKs |

The files hold no order, purchase-order, stock-adjustment or customer data, so JSON shapes below come from the
SQL functions that write them, not from real rows.

**Important:** the `org_zpu` schema in the demo project (`ghtvkulwxnxhhtaffzwr`) is a different, idealized design
(costs, tax, discounts, channel, returns, expenses, targets, `updated_at` everywhere). It does not match these files
and must not be used as evidence of what ZPU supports.

## 2. Tables (14, all in `public`, one Supabase project for storefront and staff portal)
| Table | Key | Relevant to analytics? |
|---|---|---|
| `products` | `id` bigint | **Yes**: catalog, list price, current stock |
| `suppliers` | `brand` text | Yes: brand dimension (contact details are not needed) |
| `orders` | `no` bigint (shown as `ZPU-<no>`) | **Yes**: one row per order; lines live in `items` jsonb |
| `order_updates` | identity | **Yes**: status history, written by trigger |
| `purchase_orders` | `no` bigint | Possibly (inbound stock); `items` jsonb shape not defined in the SQL |
| `stock_adjustments` | identity | Possibly (manual stock changes with reason) |
| `jobs` | `no` bigint | Unknown: "build service", whole record is opaque `data` jsonb |
| `profiles`, `payment_accounts`, `wallets`, `payment_pins`, `carts`, `audit_logs`, `app_settings` | | **No**: accounts, payment data, settings. Must not be read by the adapter |

## 3. Against contract v1.3, entity by entity

### order_lines: feasible, with three caveats
- **Line source:** each element of `orders.items`. Normal line: `{pid, name, q, price}`. Custom PC build: `{name, q, price}`
  with **no `pid`**; the parts' stock is deducted but the parts are not recorded on the order. The approved contract
  already covers this: the build would use the deleted/unknown placeholder product with its original name kept
  (the baseline test "ZPU custom PC build uses the placeholder product" exists for this case).
- **Line identity:** there is no line ID. The only option is `(order no, position in the array)`. That is stable only
  if the line array is never edited. Staff have full write access to `orders` (`orders_staff` policy), so edits are possible.
- **Amounts:** `price` is the unit price at the time of sale (copied from `products.price`); line total = price × q;
  `orders.total` = sum of lines. No shipping fee, discount, tax or currency field exists anywhere.
- **Time:** `orders.ts` = order time as epoch milliseconds (the contract's "epoch ms converted" case).
- **Statuses** written by the code: `Pending` (default), `Processing`, `Out for delivery`, `Completed`, `Cancelled`.
  There is **no CHECK constraint**, so the portal could write other values; unknown values would have to be quarantined.
  `Out for delivery` has no direct contract equivalent (proposal below).

### Change detection (the cursor): the main gap
- `orders` has **no `updated_at`**. Status changes are logged in `order_updates` (trigger, with a millisecond `ts`),
  so "last changed" can be computed as the later of `orders.ts` and the newest `order_updates.ts` for that order.
- **Not detectable:** staff edits to items, total or address without a status change, and **hard deletes** of
  orders (their `order_updates` rows are deleted with them by cascade).
- `products.upd` (epoch ms) is set when an order or cancellation changes stock. Whether the portal sets it on other
  edits cannot be told from the SQL (the portal's code was not supplied).
- Options (each needs a decision; any change to ZPU's own database needs ZPU's owner, never us):
  (a) ZPU adds an `updated_at` trigger and a deletion log on `orders` and `products`;
  (b) OmniSpace re-reads all orders each run and reconciles (workable while volumes are small);
  (c) accept the gap and document it.

### returns: not supported
There is no returns table. Customers can cancel while `Pending` or `Processing`; cancelling puts stock back and refunds
practice wallets. So `supports.returns = false`; cancellations arrive as the `Cancelled` status.

### products: feasible
`id`, `sku` (unique; set on all 548 seeds), `name` (unique), `brand`, `cat`/`category`/`subcategory`, `price`, `stock`.
**No cost column.** `old_price` is a "was" price for display (0 on all 548 seeds), not a recorded discount.
`c` holds two display colours only.

### inventory_snapshots: current stock only
`products.stock` is the current quantity only. There is no history table. Order-driven stock changes are not logged as
movements; only manual `stock_adjustments` and purchase-order receipts are. So `supports.inventory_history = false`.
Daily snapshots could only be taken by OmniSpace itself going forward (decision D10).

### expenses, targets: not present
`supports.expenses = false`, `supports.targets = false`.

### control_totals: derivable
Lines and net sales per local date can be computed by the adapter from `orders`.

### Capability summary (proposed `meta`, to be approved)
| Field | Proposed value | Basis |
|---|---|---|
| organization_code | `ZPU` (placeholder now `ZPU_PENDING`) | needs approval |
| currency_code | PHP | **not stated in the files**: needs confirmation |
| order_time_precision | datetime | epoch ms timestamps |
| tax_basis | not_tracked, or inclusive if prices include VAT | **needs confirmation** |
| cost_basis (per line) | not_tracked | no cost anywhere |
| discount_basis (per line) | not_tracked | no discount data |
| supports.returns / expenses / targets / inventory_history | false / false / false / false | section 3 |
| supports.channel | false (unless confirmed) | orders come from the storefront's `place_order`, but staff can also write orders directly |

## 4. Personal and payment data (must never leave ZPU)
- `orders`: customer name, e-mail, phone, delivery address, and a payment label with the **last 4 digits** of the
  account or card.
- `profiles` (e-mail, name), `payment_accounts` (mobile, bank account), `wallets` (balances), `payment_pins` (PIN hashes).

The adapter must emit none of these. A customer reference, if wanted, would be a one-way pseudonym of `orders.user_id`,
which is NULL for orders whose profile was deleted. As with the approved adapters, the read path should be a narrow,
read-only view layer on ZPU's side, never direct table access.

## 5. Observations about ZPU's own security (for ZPU's owner; not ours to change)
- Supabase's default grants are kept, so `anon` and `authenticated` hold privileges on every `public` table; row-level
  security is the only barrier. It is enabled on all 14 tables.
- `confirm_my_order_received` is executable by `anon`. It is harmless in practice: with no signed-in user it finds no order.
- Payments are explicitly practice payments ("any PIN is accepted").

## 6. Decisions needed before a ZPU adapter (D9 sub-items)
1. Organization code (`ZPU`?).
2. Currency: are all prices PHP?
3. Tax: do prices include VAT (`inclusive`) or is tax not tracked?
4. Status mapping: `Out for delivery` → `Processing` (proposed), others map one-to-one; unknown → quarantine.
5. Line identity: `<order no>-<array position>`; accept the risk that staff edits to `items` change it, or ask ZPU to stop editing lines.
6. Change detection: option (a), (b) or (c) above.
7. Channel: report as unknown (`supports.channel = false`) or confirm that all orders are online.
8. Build service (`jobs`): out of scope, or does it carry revenue that should be reported?
9. Purchase orders: is the `items` jsonb shape available (it may carry unit costs, which would still be purchase cost, not cost at sale)?

## ProGear and KpopHAVEN (same delivery)
The nine ProGear migrations and the four KpopHAVEN files are **byte-identical** to `baseline/source_schema_references`,
which the approved v1.3 adapters were built and tested against. No adapter change is needed. ProGear's `README.md` is new
(kept in `progear_handoff/`); it adds no schema change. It notes that ProGear's own project grants `anon` read access
to 9 catalog tables, which is a source-side setting.
