#!/usr/bin/env bash
# Local tests for source_side/kpophaven/020_omnispace_api_adapter.sql (version 2, final schema).
# LOCAL PostgreSQL only; never a real project. Usage:
#   run_020_kpop_v2_tests.sh <KPOP_HAVEN_PH_FINAL_SCHEMA.sql> <socket_dir> <port>
set -uo pipefail
SCHEMA="$1"; SOCK="$2"; PORT="$3"
HERE="$(cd "$(dirname "$0")" && pwd)"
CT="$HERE/../010_kpop_change_tracking.sql"
ADAPTER="$HERE/../020_omnispace_api_adapter.sql"
P="psql -h $SOCK -p $PORT -U postgres -X -q -v ON_ERROR_STOP=1"
Q="psql -h $SOCK -p $PORT -U postgres -X -At"
export PGOPTIONS="-c client_min_messages=warning"
pass=0; fail=0
ok(){ if [ "$1" = 0 ]; then echo "PASS  $2"; pass=$((pass+1)); else echo "FAIL  $2${3:+   [$3]}"; fail=$((fail+1)); fi; }
eq(){ [ "$1" = "$2" ] && ok 0 "$3" || ok 1 "$3" "expected '$2', got '$1'"; }
like(){ printf '%s' "$1" | grep -qE "$2" && ok 0 "$3" || ok 1 "$3" "did not match '$2', got '$1'"; }

WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT

# Patch the schema (same as 010 tests: remove 2 bad REVOKE lines)
cp "$SCHEMA" "$WORK/schema.sql"
grep -n 'REVOKE ALL PRIVILEGES ON SEQUENCE "kph_private"."audit_log" \|REVOKE ALL PRIVILEGES ON SEQUENCE "kph_private"."development_expiry_runs" ' "$WORK/schema.sql" | cut -d: -f1 > "$WORK/bad"
[ "$(wc -l < "$WORK/bad")" -eq 2 ] && sed -i "$(paste -sd';' "$WORK/bad" | sed 's/;/d;/g')d" "$WORK/schema.sql"

build(){
  $P -d postgres -c "drop database if exists $1" -c "create database $1" >/dev/null
  $P -d "$1" -f "$HERE/supabase_stubs.sql" >/dev/null
  $P -d "$1" -f "$WORK/schema.sql" >/dev/null
}

echo "=== Building database, loading 010 and 020 ==="
build kt_020 >/dev/null
$P -d kt_020 -f "$HERE/fixture.sql" >/dev/null; ok $? "fixture loads"
$P -d kt_020 -f "$CT" >/dev/null; ok $? "010 change tracking loads"
$P -d kt_020 -f "$ADAPTER" >/dev/null; ok $? "020 adapter loads"

# ---------------------------------------------------------------- idempotence
$P -d kt_020 -f "$ADAPTER" >/dev/null; ok $? "020 adapter idempotent (second apply)"

# ---------------------------------------------------------------- schema structure
eq "$($Q -d kt_020 -c "select count(*) from information_schema.schemata where schema_name='omnispace_api'")" 1 "omnispace_api schema exists"
eq "$($Q -d kt_020 -c "select count(*) from omnispace_api.config")" 2 "config has 2 rows"
eq "$($Q -d kt_020 -c "select value from omnispace_api.config where key='organization_code'")" "KPOP" "organization_code = KPOP"
eq "$($Q -d kt_020 -c "select value from omnispace_api.config where key='currency_code'")" "PHP" "currency_code = PHP"

# ---------------------------------------------------------------- meta()
META=$($Q -d kt_020 -c "select omnispace_api.meta()")
like "$META" '"organization_code".*"KPOP"' "meta() has organization_code KPOP"
like "$META" '"contract_version".*"1.3"' "meta() has contract_version 1.3"
like "$META" '"timezone".*"Asia/Manila"' "meta() has timezone Asia/Manila"
like "$META" '"currency_code".*"PHP"' "meta() has currency_code PHP"
like "$META" '"order_time_precision".*"datetime"' "meta() has order_time_precision datetime"
like "$META" '"tax_basis".*"not_tracked"' "meta() has tax_basis not_tracked"
like "$META" '"returns".*true' "meta() supports.returns = true"
like "$META" '"channel".*true' "meta() supports.channel = true"
like "$META" '"expenses".*false' "meta() supports.expenses = false"
like "$META" '"targets".*false' "meta() supports.targets = false"

# ---------------------------------------------------------------- order_lines view
# The fixture has 1 order with 2 items (walk-in pickup, placed/unpaid, no discount)
LINES=$($Q -d kt_020 -c "select count(*) from omnispace_api.v_order_lines")
eq "$LINES" 2 "v_order_lines has 2 rows from fixture"

LINE1=$($Q -d kt_020 -c "select record from omnispace_api.v_order_lines where record_key like '%e0000000-0000-4000-8000-000000000001'")
like "$LINE1" '"source_order_id".*"KPH-TEST-1"' "order_line has source_order_id = reference"
like "$LINE1" '"order_status".*"Pending"' "placed/unpaid -> Pending"
like "$LINE1" '"source_status".*"placed/unpaid"' "source_status = fulfillment/payment"
like "$LINE1" '"channel_type".*"Walk-in"' "walk_in=true -> Walk-in"
like "$LINE1" '"unit_price".*"580.00"' "58000 centavos -> 580.00"
like "$LINE1" '"discount_amount".*"0.00"' "no discount -> 0.00"
like "$LINE1" '"cost_basis".*"not_tracked"' "cost_basis = not_tracked"
like "$LINE1" '"currency_code".*"PHP"' "currency_code = PHP"
like "$LINE1" '"product_identity".*"known"' "product_identity = known"
like "$LINE1" '"source_product_id"' "has source_product_id"

# ---------------------------------------------------------------- order_ts format: ISO 8601 with 3 ms digits and Z
TS=$($Q -d kt_020 -c "select record->>'order_ts' from omnispace_api.v_order_lines limit 1")
like "$TS" '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$' "order_ts is ISO 8601 with ms and Z"

# ---------------------------------------------------------------- source_updated_at format
SU=$($Q -d kt_020 -c "select record->>'source_updated_at' from omnispace_api.v_order_lines limit 1")
like "$SU" '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$' "source_updated_at is ISO 8601 with ms and Z"

# ---------------------------------------------------------------- products view
PRODS=$($Q -d kt_020 -c "select count(*) from omnispace_api.v_products")
eq "$PRODS" 2 "v_products has 2 rows (one per variant)"

PROD1=$($Q -d kt_020 -c "select record from omnispace_api.v_products where record_key='e0000000-0000-4000-8000-000000000001'")
like "$PROD1" '"sku".*"TST-ALB-1"' "product has sku from variant"
like "$PROD1" '"category".*"Albums"' "product has category"
like "$PROD1" '"subcategory".*"Test Artist"' "product has artist as subcategory"
like "$PROD1" '"cost_basis".*"not_tracked"' "product cost_basis = not_tracked"
like "$PROD1" '"list_price".*"580.00"' "list_price = variant price_centavos / 100"

# ---------------------------------------------------------------- control_totals (no completed orders in fixture yet)
CT_COUNT=$($Q -d kt_020 -c "select coalesce(sum((record->>'order_lines')::int), 0) from omnispace_api.v_control_totals")
eq "$CT_COUNT" 0 "control_totals has 0 completed lines (fixture has placed order)"

# ---------------------------------------------------------------- empty entities
eq "$($Q -d kt_020 -c "select count(*) from omnispace_api.v_expenses")" 0 "v_expenses is empty"
eq "$($Q -d kt_020 -c "select count(*) from omnispace_api.v_targets")" 0 "v_targets is empty"

# ---------------------------------------------------------------- returns (no refund in basic fixture)
eq "$($Q -d kt_020 -c "select count(*) from omnispace_api.v_returns")" 0 "v_returns is 0 (no refunds in fixture)"

# ---------------------------------------------------------------- withheld
eq "$($Q -d kt_020 -c "select count(*) from omnispace_api.v_withheld")" 0 "v_withheld is 0 (no problematic rows)"

# ================================================================
# PHASE 2: Extended fixture — discount allocation, completed order, refund, payment
# ================================================================
echo ""
echo "=== Phase 2: extended fixture ==="

$P -d kt_020 <<'SQL'
-- A second order: online delivery, 3 items, order-level discount of 50 PHP (5000 centavos)
insert into public.suppliers (id, name, contact) values ('50000000-0000-4000-8000-000000000001', 'Test Supplier', '{}');
update public.products set supplier_id='50000000-0000-4000-8000-000000000001' where id='d0000000-0000-4000-8000-000000000001';
-- add a 3rd variant
insert into public.product_variants (id, product_id, sku, label, price_centavos, is_default, sellable, report_origin)
  values ('e0000000-0000-4000-8000-000000000003', 'd0000000-0000-4000-8000-000000000001', 'TST-ALB-3', 'Collectors', 150000, false, true, 'development');

-- shipping zone (needed for delivery orders per orders_check2)
insert into public.shipping_zones (id, code, name, enabled, cod_enabled) values ('5a000000-0000-4000-8000-000000000001', 'NCR', 'Metro Manila', true, true);

-- customer
insert into public.customers (id, display_name, email, phone, auth_user_id)
  values ('cc000000-0000-4000-8000-000000000001', 'Test Fan', 'test@example.com', '09000000000', null);

insert into public.orders (id, reference, customer_id, branch_id, walk_in, method, fulfillment, payment, contact_snapshot, destination_snapshot,
                           shipping_rule_version, shipping_zone_id, placed_at, subtotal_centavos, discount_centavos, shipping_centavos, report_origin)
  values ('f0000000-0000-4000-8000-000000000002', 'KPH-TEST-2', 'cc000000-0000-4000-8000-000000000001', 'b0000000-0000-4000-8000-000000000001',
          false, 'delivery', 'completed', 'paid',
          '{}', '{}', 1, '5a000000-0000-4000-8000-000000000001', '2026-12-05 14:30:00+08', 307000, 5000, 18000, 'development');
-- 3 items: variant 1 (qty 1 = 58000), variant 2 (qty 1 = 99000), variant 3 (qty 1 = 150000)
-- total gross = 307000, discount = 5000
insert into public.order_items (order_id, variant_id, name_snapshot, sku_snapshot, variant_snapshot, quantity, unit_price_centavos)
  values ('f0000000-0000-4000-8000-000000000002', 'e0000000-0000-4000-8000-000000000001', 'Test Album', 'TST-ALB-1', 'Standard', 1, 58000),
         ('f0000000-0000-4000-8000-000000000002', 'e0000000-0000-4000-8000-000000000002', 'Test Album', 'TST-ALB-2', 'Deluxe', 1, 99000),
         ('f0000000-0000-4000-8000-000000000002', 'e0000000-0000-4000-8000-000000000003', 'Test Album', 'TST-ALB-3', 'Collectors', 1, 150000);

-- Payment: GCash confirmed
insert into public.payments (id, order_id, method, expected_centavos, created_at)
  values ('aa000000-0000-4000-8000-000000000001', 'f0000000-0000-4000-8000-000000000002', 'gcash', 320000, '2026-12-05 14:35:00+08');
insert into public.payment_events (id, payment_id, kind, amount_centavos, transaction_reference, occurred_at, report_origin)
  values ('bb000000-0000-4000-8000-000000000001', 'aa000000-0000-4000-8000-000000000001', 'verified', 320000, 'GC-REF-001', '2026-12-05 14:36:00+08', 'development');

-- Refund on order 2
insert into public.refunds (id, payment_event_id, amount_centavos, reason, state, created_at, completed_at, report_origin)
  values ('dd000000-0000-4000-8000-000000000001', 'bb000000-0000-4000-8000-000000000001', 5000, 'damaged item', 'completed', '2026-12-06 10:00:00+08', '2026-12-06 11:00:00+08', 'development');
SQL
ok $? "extended fixture loads"

# ---------------------------------------------------------------- discount allocation (largest remainder)
# gross: v1=58000, v2=99000, v3=150000. total=307000. discount=5000.
# floor: 58000*5000/307000 = 944, 99000*5000/307000 = 1612, 150000*5000/307000 = 2443
# remainders: 58000*5000 mod 307000 = 290000-944*307000=290000-289808=192
#             99000*5000 mod 307000 = 495000-1612*307000=495000-494884=116
#             150000*5000 mod 307000 = 750000-2443*307000=750000-750001=-1? let me recalc
# Actually: div(58000*5000, 307000)=div(290000000,307000)=944  mod=290000000-944*307000=290000000-289808000=192000
# Wait, these are bigint centavos. Let me just check the sum = 5000 and each is a valid allocation.

DISC_SUM=$($Q -d kt_020 -c "
  select sum((record->>'discount_amount')::numeric * 100)::int
  from omnispace_api.v_order_lines
  where record->>'source_order_id' = 'KPH-TEST-2'")
eq "$DISC_SUM" 5000 "discount allocation sums to order discount (5000 centavos)"

# Each line's discount must be non-negative
DISC_NEG=$($Q -d kt_020 -c "
  select count(*) from omnispace_api.v_order_lines
  where record->>'source_order_id' = 'KPH-TEST-2'
    and (record->>'discount_amount')::numeric < 0")
eq "$DISC_NEG" 0 "no negative discount allocations"

# ---------------------------------------------------------------- shipping allocation
SHIP_SUM=$($Q -d kt_020 -c "
  select sum((record->>'shipping_fee')::numeric * 100)::int
  from omnispace_api.v_order_lines
  where record->>'source_order_id' = 'KPH-TEST-2'")
eq "$SHIP_SUM" 18000 "shipping allocation sums to order shipping (18000 centavos)"

# ---------------------------------------------------------------- completed order status
O2_STATUS=$($Q -d kt_020 -c "
  select distinct record->>'order_status' from omnispace_api.v_order_lines
  where record->>'source_order_id' = 'KPH-TEST-2'")
eq "$O2_STATUS" "Completed" "completed/paid -> Completed"

# ---------------------------------------------------------------- channel_type for delivery
O2_CHANNEL=$($Q -d kt_020 -c "
  select distinct record->>'channel_type' from omnispace_api.v_order_lines
  where record->>'source_order_id' = 'KPH-TEST-2'")
eq "$O2_CHANNEL" "Online" "walk_in=false, method=delivery -> Online"

# ---------------------------------------------------------------- payment_method
O2_PM=$($Q -d kt_020 -c "
  select distinct record->>'payment_method' from omnispace_api.v_order_lines
  where record->>'source_order_id' = 'KPH-TEST-2'")
eq "$O2_PM" "gcash" "payment_method = gcash from verified payment"

# ---------------------------------------------------------------- control_totals for completed lines
CT2=$($Q -d kt_020 -c "
  select (record->>'order_lines')::int from omnispace_api.v_control_totals
  where record->>'control_date' = '2026-12-05'")
eq "$CT2" 3 "control_totals: 3 completed lines on 2026-12-05"

# ---------------------------------------------------------------- returns (refund row)
eq "$($Q -d kt_020 -c "select count(*) from omnispace_api.v_returns")" 1 "v_returns has 1 row (the refund)"
RET=$($Q -d kt_020 -c "select record from omnispace_api.v_returns limit 1")
like "$RET" '"source_order_id".*"KPH-TEST-2"' "return has source_order_id = KPH-TEST-2"
like "$RET" '"refund_amount".*"50.00"' "refund_amount = 50.00 (5000 centavos)"
like "$RET" '"reason".*"damaged item"' "return reason = damaged item"
like "$RET" '"is_deleted".*false' "completed refund -> is_deleted=false"

# ---------------------------------------------------------------- products: supplier
PROD_S=$($Q -d kt_020 -c "select record->>'supplier' from omnispace_api.v_products where record_key='e0000000-0000-4000-8000-000000000001'")
eq "$PROD_S" "Test Supplier" "product has supplier name"

# ================================================================
# PHASE 3: get_page() pagination and validation
# ================================================================
echo ""
echo "=== Phase 3: get_page() ==="

# Use a far-future updated_until so the 60-second lag does not filter out test data
FUT='2099-12-31T23:59:59.999Z'

# Basic call
PAGE=$($Q -d kt_020 -c "select omnispace_api.get_page('order_lines', '2000-01-01T00:00:00.000Z', null, '$FUT')")
like "$PAGE" '"contract_version".*"1.3"' "get_page returns contract_version 1.3"
like "$PAGE" '"entity".*"order_lines"' "get_page returns entity order_lines"
COUNT=$($Q -d kt_020 -c "select (omnispace_api.get_page('order_lines', '2000-01-01T00:00:00.000Z', null, '$FUT'))->>'count'")
eq "$COUNT" 5 "get_page order_lines returns 5 rows total"

# Products
PC=$($Q -d kt_020 -c "select (omnispace_api.get_page('products', '2000-01-01T00:00:00.000Z', null, '$FUT'))->>'count'")
eq "$PC" 3 "get_page products returns 3 rows"

# Control totals
CTC=$($Q -d kt_020 -c "select (omnispace_api.get_page('control_totals', '2000-01-01T00:00:00.000Z', null, '$FUT'))->>'count'")
eq "$CTC" 2 "get_page control_totals returns 2 rows (2 dates with order lines)"

# Returns
RC=$($Q -d kt_020 -c "select (omnispace_api.get_page('returns', '2000-01-01T00:00:00.000Z', null, '$FUT'))->>'count'")
eq "$RC" 1 "get_page returns returns 1 row"

# Expenses / targets -> 0
eq "$($Q -d kt_020 -c "select (omnispace_api.get_page('expenses', '2000-01-01T00:00:00.000Z', null, '$FUT'))->>'count'")" 0 "get_page expenses returns 0"
eq "$($Q -d kt_020 -c "select (omnispace_api.get_page('targets', '2000-01-01T00:00:00.000Z', null, '$FUT'))->>'count'")" 0 "get_page targets returns 0"

# ---------------------------------------------------------------- pagination with limit=2
PG1=$($Q -d kt_020 -c "select omnispace_api.get_page('order_lines', '2000-01-01T00:00:00.000Z', null, '$FUT', 2)")
PG1_COUNT=$($Q -d kt_020 -c "select (('$PG1')::jsonb)->>'count'")
eq "$PG1_COUNT" 2 "page 1 (limit=2) returns 2 rows"
PG1_NEXT=$($Q -d kt_020 -c "select (('$PG1')::jsonb)->'next' is not null")
eq "$PG1_NEXT" "t" "page 1 has next cursor"

# ---------------------------------------------------------------- error handling
ERR=$($Q -d kt_020 -c "select omnispace_api.get_page('nonexistent', '2000-01-01T00:00:00.000Z')" 2>&1)
like "$ERR" 'PT400|UNKNOWN_ENTITY' "unknown entity -> PT400"

ERR2=$($Q -d kt_020 -c "select omnispace_api.get_page('order_lines', 'not-a-date')" 2>&1)
like "$ERR2" 'PT400|BAD_UPDATED_SINCE' "bad date -> PT400"

ERR3=$($Q -d kt_020 -c "select omnispace_api.get_page('inventory_snapshots', '2000-01-01T00:00:00.000Z')" 2>&1)
like "$ERR3" 'PT501|ENTITY_NOT_IMPLEMENTED' "inventory_snapshots -> PT501"

# ---------------------------------------------------------------- money format: always 2 decimals
PRICE=$($Q -d kt_020 -c "select record->>'unit_price' from omnispace_api.v_order_lines limit 1")
like "$PRICE" '^[0-9]+\.[0-9]{2}$' "unit_price has exactly 2 decimal places"

# ================================================================
# PHASE 4: Status mapping tests
# ================================================================
echo ""
echo "=== Phase 4: status mapping ==="

eq "$($Q -d kt_020 -c "select omnispace_api.derive_status('placed', 'unpaid')")" "Pending" "placed/unpaid -> Pending"
eq "$($Q -d kt_020 -c "select omnispace_api.derive_status('processing', 'unpaid')")" "Processing" "processing/unpaid -> Processing"
eq "$($Q -d kt_020 -c "select omnispace_api.derive_status('packed', 'paid')")" "Processing" "packed/paid -> Processing"
eq "$($Q -d kt_020 -c "select omnispace_api.derive_status('shipped', 'paid')")" "Processing" "shipped/paid -> Processing"
eq "$($Q -d kt_020 -c "select omnispace_api.derive_status('ready_for_pickup', 'paid')")" "Processing" "ready_for_pickup/paid -> Processing"
eq "$($Q -d kt_020 -c "select omnispace_api.derive_status('completed', 'paid')")" "Completed" "completed/paid -> Completed"
eq "$($Q -d kt_020 -c "select omnispace_api.derive_status('cancelled', 'unpaid')")" "Cancelled" "cancelled/unpaid -> Cancelled"
eq "$($Q -d kt_020 -c "select omnispace_api.derive_status('cancelled', 'paid')")" "Cancelled" "cancelled/paid -> Cancelled"
eq "$($Q -d kt_020 -c "select omnispace_api.derive_status('placed', 'awaiting_verification')")" "Processing" "placed/awaiting_verification -> Processing"
eq "$($Q -d kt_020 -c "select omnispace_api.derive_status('placed', 'paid')")" "Processing" "placed/paid -> Processing"

# ================================================================
# PHASE 5: Access control
# ================================================================
echo ""
echo "=== Phase 5: access control ==="

# omnispace_reader should have execute on meta() and get_page()
eq "$($Q -d kt_020 -c "select has_function_privilege('omnispace_reader', 'omnispace_api.meta()', 'execute')")" "t" "omnispace_reader can execute meta()"
eq "$($Q -d kt_020 -c "select has_function_privilege('omnispace_reader', 'omnispace_api.get_page(text,text,text,text,integer)', 'execute')")" "t" "omnispace_reader can execute get_page()"
# public should NOT
eq "$($Q -d kt_020 -c "select has_function_privilege('public', 'omnispace_api.meta()', 'execute')")" "f" "public cannot execute meta()"

# ================================================================
echo ""
echo "=== Results: $pass passed, $fail failed ==="
[ "$fail" -eq 0 ] && exit 0 || exit 1
