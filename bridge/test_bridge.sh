#!/usr/bin/env bash
# Tests the warehouse bridge end to end on two DISPOSABLE local databases (never a real project):
#   bridge_wh_test       the loader's warehouse (loader/sql/001_warehouse.sql), seeded with contract v1.3 records
#                        shaped exactly like the ones the loader stores (same keys and value formats)
#   bridge_central_test  every central migration (supabase/migrations), as the website's database
# Connection comes from PGHOST/PGPORT/PGUSER. Exit 0 only if every check passes.
set -uo pipefail
cd "$(dirname "$0")/.."
P="psql -X -q -v ON_ERROR_STOP=1"
WH=bridge_wh_test; C=bridge_central_test
pg_isready -q || { echo "FAIL  local Postgres is not reachable; nothing was tested"; exit 2; }
dsn() { printf 'dbname=%s' "$1"; [ -n "${PGHOST:-}" ] && printf ' host=%s' "$PGHOST"; [ -n "${PGPORT:-}" ] && printf ' port=%s' "$PGPORT";
        [ -n "${PGUSER:-}" ] && printf ' user=%s' "$PGUSER"; true; }
q() { psql -X -At -d "$1" -c "$2"; }
pass=0; fail=0
check() { if [ "$2" = "$3" ]; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1 (expected '$3', got '$2')"; fail=$((fail+1)); fi; }

$P -d postgres -c "drop database if exists $WH" -c "drop database if exists $C" -c "create database $WH" -c "create database $C" >/dev/null
$P -d $C -f supabase/tests/local_stubs.sql >/dev/null
for f in $(ls supabase/migrations/*.sql | sort); do $P -d $C -f "$f" >/dev/null 2>&1 || { echo "FAIL  migration ${f##*/}"; exit 1; }; done
$P -d $WH -f loader/sql/001_warehouse.sql >/dev/null

# ---------------------------------------------------------------- seed the warehouse
$P -d $WH >/dev/null <<'SQL'
create function pg_temp.ts(t timestamptz) returns text language sql immutable as
  $$ select to_char(t at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"') $$;
create function pg_temp.put(tbl text, org text, rec jsonb, extra jsonb default '{}') returns void language plpgsql as $$
begin
  execute format('insert into omnispace_wh.%I select (jsonb_populate_record(null::omnispace_wh.%I, $1)).*', tbl, tbl)
  using jsonb_build_object('is_deleted', false) || rec || extra || jsonb_build_object('org_code', org, 'record', rec, 'loaded_at', now());
end $$;

-- products: 3 per org, one not costed (KPOP does not track cost)
select pg_temp.put('product', o, jsonb_build_object('sku', o || '-' || i, 'brand', 'House', 'category', 'Albums',
  'subcategory', 'Standard', 'is_active', true, 'unit_cost', case when o = 'KPOP' then null else '100.00' end,
  'cost_basis', case when o = 'KPOP' then 'not_tracked' else 'standard' end, 'is_deleted', false, 'list_price', '250.00',
  'product_name', 'Item ' || i, 'organization_code', o, 'source_product_id', i::text,
  'source_updated_at', pg_temp.ts('2026-11-01 08:00+08'::timestamptz + i * interval '1 second')))
from unnest(array['KPOP','PSG','ZPU']) o, generate_series(1, 3) i;

-- sale lines: KPOP 1,100 (more than two pages of 500), PSG 300, ZPU 20 (not copied); Nov 1 to Nov 22
create temp table l as
select o, n, ('2026-11-01 09:00+08'::timestamptz + (n % 22) * interval '1 day' + n * interval '7 seconds') as ts,
       1 + n % 3 as qty, case when n % 10 = 0 then 'Cancelled' when n % 15 = 0 then 'Pending' else 'Completed' end as st
  from (values ('KPOP', 1100), ('PSG', 300), ('ZPU', 20)) v(o, cnt), generate_series(1, v.cnt) n;
select pg_temp.put('order_line', o, jsonb_build_object('city', 'Bacolod City', 'region', 'Western Visayas', 'line_no', 1,
  'order_ts', pg_temp.ts(ts), 'platform', 'Store', 'province', 'Negros Occidental', 'quantity', qty,
  'unit_cost', case when o = 'KPOP' then null else '100.00' end, 'cost_basis', case when o = 'KPOP' then 'not_tracked' else 'at_sale' end,
  'is_deleted', false, 'tax_amount', '30.00', 'unit_price', '250.00', 'channel_type', 'Walk-in', 'customer_ref', null,
  'order_status', st, 'shipping_fee', '0.00', 'currency_code', 'PHP', 'source_status', lower(st), 'discount_basis', 'tracked',
  'payment_method', 'GCash', 'discount_amount', case when n % 4 = 0 then '20.00' else '0.00' end,
  'source_order_id', o || '-ORD-' || n, 'product_identity', 'known', 'organization_code', o,
  'source_product_id', (1 + n % 3)::text, 'source_updated_at', pg_temp.ts(ts), 'source_order_line_id', (1000 + n)::text),
  jsonb_build_object('sales_date', (ts at time zone 'Asia/Manila')::date))
from l;

-- returns: one for a line the warehouse has, one for a sale from before the warehouse's first day (quarantined)
select pg_temp.put('return_line', 'KPOP', r, jsonb_build_object('returned_date', (r ->> 'returned_at')::timestamptz::date))
from (values
  (jsonb_build_object('reason', 'Changed mind', 'restocked', null, 'is_deleted', false, 'returned_at', '2026-11-20T01:00:00.000Z',
     'channel_type', 'Walk-in', 'tax_refunded', '30.00', 'currency_code', 'PHP', 'refund_amount', '250.00', 'return_quantity', 1,
     'source_order_id', 'KPOP-ORD-1', 'source_return_id', 'R1', 'organization_code', 'KPOP', 'source_product_id', '2',
     'source_updated_at', '2026-11-20T01:00:00.000Z', 'source_order_line_id', '1001', 'source_return_line_id', 'R1')),
  (jsonb_build_object('reason', 'Damaged', 'restocked', null, 'is_deleted', false, 'returned_at', '2026-11-21T01:00:00.000Z',
     'channel_type', 'Walk-in', 'tax_refunded', '30.00', 'currency_code', 'PHP', 'refund_amount', '250.00', 'return_quantity', 1,
     'source_order_id', 'KPOP-OLD-9', 'source_return_id', 'R2', 'organization_code', 'KPOP', 'source_product_id', '2',
     'source_updated_at', '2026-11-21T01:00:00.000Z', 'source_order_line_id', '999', 'source_return_line_id', 'R2'))) v(r);

-- inventory: three days of snapshots for every product
select pg_temp.put('inventory_snapshot', o, jsonb_build_object('unit_cost', case when o = 'KPOP' then null else '100.00' end,
  'cost_basis', case when o = 'KPOP' then 'not_tracked' else 'standard' end, 'currency_code', 'PHP', 'reorder_level', 5,
  'snapshot_date', d::date::text, 'quantity_on_hand', 20 + i, 'organization_code', o, 'quantity_reserved', 0, 'source_product_id', i::text,
  'source_updated_at', pg_temp.ts(d + interval '16 hours')))
from unnest(array['KPOP','PSG']) o, generate_series(1, 3) i, generate_series('2026-11-20'::date, '2026-11-22'::date, '1 day') d;

-- expenses and targets (target_month in the contract's own "YYYY-MM-01" form)
select pg_temp.put('expense', o, jsonb_build_object('amount', '42500.00', 'category', 'Advertising', 'tax_amount', '4553.57',
  'description', 'Advertising Nov 2026', 'expense_date', '2026-11-10', 'currency_code', 'PHP', 'organization_code', o,
  'source_expense_id', '57', 'source_updated_at', '2026-11-09T16:00:00.000Z')) from unnest(array['KPOP','PSG']) o;
select pg_temp.put('target', o, jsonb_build_object('metric', 'net_sales', 'target_month', m, 'currency_code', 'PHP',
  'target_amount', '127030.00', 'source_target_id', o || m, 'organization_code', o,
  'source_updated_at', '2026-09-30T16:00:00.000Z'))
from unnest(array['KPOP','PSG']) o, unnest(array['2026-10-01','2026-11-01','2026-12-01']) m;

-- control totals: the store's own daily count and net sales of completed lines, so central reconciliation matches
select pg_temp.put('control_total', o, jsonb_build_object('net_sales', to_char(s, 'FM999999990.00'), 'order_lines', c,
  'control_date', d::text, 'organization_code', o, 'source_updated_at', pg_temp.ts(d + interval '23 hours')))
from (select o, (ts at time zone 'Asia/Manila')::date d, count(*) c, sum(qty * 250 - case when n % 4 = 0 then 20 else 0 end) s
        from l where st = 'Completed' and o in ('KPOP','PSG') group by 1, 2) x;
SQL

export OMNISPACE_WAREHOUSE_DSN="$(dsn $WH)" OMNISPACE_CENTRAL_DSN="$(dsn $C)"
lines() { q $WH "select count(*) from omnispace_wh.order_line where org_code in ('KPOP','PSG') and not is_deleted"; }

# ---------------------------------------------------------------- first run: full copy
out=$(bash bridge/central_sync.sh); code=$?
check "first run exits 0" "$code" 0
check "the log shows only organizations, entities and statuses (no counts, data or hosts)" \
  "$(echo "$out" | grep -cvE '^(KPOP|PSG)$|^  [a-z_]+ (succeeded|partial|nothing_new)$|^  (KPOP|PSG): ok$')" 0
check "every sale line of KPOP and PSG is in core.fact_sales_line" "$(q $C 'select count(*) from core.fact_sales_line')" "$(lines)"
check "ZPU is not copied unless it is listed in OMNISPACE_BRIDGE_ORGS" \
  "$(q $C "select count(*) from core.fact_sales_line f join org.organization o using (org_key) where o.org_code like 'ZPU%'")" 0
check "KPOP's 1,100 lines went in three pages under one batch" \
  "$(q $C "select count(*) from integration.sync_batch b join org.organization o using (org_key) where o.org_code = 'KPOP' and entity = 'order_lines'")" 1
check "net sales of completed lines in the daily summary equal the warehouse's" \
  "$(q $C "select sum(net_sales_php) from reporting.daily_org_channel")" \
  "$(q $WH "select to_char(sum(quantity * unit_price - discount_amount), 'FM999999990.00') from omnispace_wh.order_line where org_code in ('KPOP','PSG') and order_status = 'Completed'")"
check "every day reconciles against the store's control totals" \
  "$(q $C "select count(*) filter (where status = 'match') || '/' || count(*) from integration.reconciliation")" \
  "$(q $WH "select count(*) || '/' || count(*) from omnispace_wh.control_total where org_code in ('KPOP','PSG')")"
check "targets in the contract's YYYY-MM-01 form load (3 months x 2 orgs)" "$(q $C 'select count(*) from core.fact_targets')" 6
check "products, expenses and inventory load" \
  "$(q $C "select (select count(*) from core.dim_product) || ' ' || (select count(*) from core.fact_expenses) || ' ' || (select count(*) from core.fact_inventory_snapshot)")" "6 2 18"
check "a return of a sale the warehouse does not have is quarantined; the other loads" \
  "$(q $C "select (select count(*) from core.fact_returns) || ' ' || (select count(*) from integration.quarantine_record where entity = 'returns')")" "1 1"
check "KPOP and PSG connections show a successful sync" "$(q $C "select string_agg(c.status, ',' order by c.org_key) from org.org_connection c join org.organization o using (org_key) where o.org_code in ('KPOP','PSG')")" "ok,ok"
check "every batch is closed and logged as a bridge run" \
  "$(q $C "select count(*) filter (where status in ('succeeded','partial')) = count(*) and count(*) = (select count(*) from integration.sync_log where details ->> 'source' = 'warehouse_bridge') from integration.sync_batch")" t
check "the website's daily KPI view has rows" "$(q $C "select count(*) > 0 from api.v_daily_kpis")" t

# ---------------------------------------------------------------- second run: nothing new, nothing written
batches=$(q $C 'select count(*) from integration.sync_batch')
out=$(bash bridge/central_sync.sh); code=$?
check "a second run with nothing new exits 0" "$code" 0
check "a second run opens no batches" "$(q $C 'select count(*) from integration.sync_batch')" "$batches"
check "a second run reports nothing new for every entity" "$(echo "$out" | grep -c 'nothing_new')" 14

# ---------------------------------------------------------------- incremental: a correction, a deletion, a new sale
$P -d $WH >/dev/null <<'SQL'
create function pg_temp.ts(t timestamptz) returns text language sql immutable as
  $$ select to_char(t at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"') $$;
-- a correction the loader stored late: changed at the store two days ago, long before the bridge's last run
update omnispace_wh.order_line set quantity = 5, loaded_at = now(),
  record = record || jsonb_build_object('quantity', 5, 'source_updated_at', pg_temp.ts(now() - interval '2 days')),
  source_updated_at = now() - interval '2 days' where org_code = 'PSG' and source_order_line_id = '1001';
update omnispace_wh.order_line set is_deleted = true, loaded_at = now(),
  record = record || jsonb_build_object('is_deleted', true, 'source_updated_at', pg_temp.ts(now() - interval '3 minutes')),
  source_updated_at = now() - interval '3 minutes' where org_code = 'PSG' and source_order_line_id = '1002';
insert into omnispace_wh.order_line select org_code, '9999', 'PSG-ORD-9999', 1, now() - interval '2 hours', current_date,
  order_status, source_status, channel_type, platform, region, province, city, payment_method, customer_ref, source_product_id,
  product_identity, quantity, unit_price, discount_amount, discount_basis, tax_amount, shipping_fee, unit_cost, cost_basis,
  currency_code, false, now() - interval '2 minutes',
  record || jsonb_build_object('source_order_line_id', '9999', 'source_order_id', 'PSG-ORD-9999',
            'order_ts', pg_temp.ts(now() - interval '2 hours'), 'source_updated_at', pg_temp.ts(now() - interval '2 minutes')), null, now()
  from omnispace_wh.order_line where org_code = 'PSG' and source_order_line_id = '1003';
SQL
out=$(bash bridge/central_sync.sh); code=$?
check "an incremental run exits 0" "$code" 0
check "only PSG's sale lines open a new batch" "$(echo "$out" | grep -c 'succeeded\|partial')" 1
check "a correction replaces the stored line" \
  "$(q $C "select quantity from core.fact_sales_line where source_order_line_id = '1001' and org_key = (select org_key from org.organization where org_code = 'PSG')")" 5
check "a deletion removes the line, a new sale adds one" "$(q $C 'select count(*) from core.fact_sales_line')" "$(lines)"

# ---------------------------------------------------------------- a late record alone, older than the central checkpoint
$P -d $WH >/dev/null <<'SQL'
update omnispace_wh.order_line set quantity = 7, loaded_at = now(), source_updated_at = '2026-11-10T00:00:00Z',
  record = record || jsonb_build_object('quantity', 7, 'source_updated_at', '2026-11-10T00:00:00.000Z')
 where org_code = 'KPOP' and source_order_line_id = '1004';
update omnispace_wh.expense set loaded_at = now(), record = record || '{"amount":"not money"}'
 where org_code = 'KPOP';
SQL
cp_before=$(q $C "select cursor_updated_at from integration.sync_checkpoint c join org.organization o using (org_key) where o.org_code = 'KPOP' and entity = 'order_lines'")
out=$(bash bridge/central_sync.sh); code=$?
check "a run with only a late record exits 0 (no cursor regression)" "$code" 0
check "the late correction is applied" \
  "$(q $C "select quantity from core.fact_sales_line where source_order_line_id = '1004' and org_key = (select org_key from org.organization where org_code = 'KPOP')")" 7
check "the checkpoint does not move backwards" \
  "$(q $C "select cursor_updated_at from integration.sync_checkpoint c join org.organization o using (org_key) where o.org_code = 'KPOP' and entity = 'order_lines'")" "$cp_before"
check "a record that fails validation is quarantined and its batch reads partial" \
  "$(echo "$out" | grep -c '^  expenses partial$') $(q $C "select count(*) from integration.quarantine_record where entity = 'expenses'")" "1 1"

# ---------------------------------------------------------------- reload after a central fault: quarantined lines load
$P -d $C >/dev/null <<'SQL'
delete from core.fact_sales_line where org_key = (select org_key from org.organization where org_code = 'PSG') and source_order_line_id::int % 3 = 0;
SQL
missing_before=$(( $(q $WH "select count(*) from omnispace_wh.order_line where org_code = 'PSG' and not is_deleted") - \
                   $(q $C "select count(*) from core.fact_sales_line where org_key = (select org_key from org.organization where org_code = 'PSG')") ))
out=$(OMNISPACE_BRIDGE_RELOAD="PSG:order_lines" bash bridge/central_sync.sh); code=$?
check "a reload run exits 0" "$code" 0
check "a reload reads only the named organization and entity again" \
  "$(echo "$out" | grep -c 'reading again from the start') $([ "$missing_before" -gt 0 ] && echo some-missing)" "1 some-missing"
check "after the reload every PSG sale line is in the central warehouse again" "$(q $C 'select count(*) from core.fact_sales_line')" "$(lines)"
out=$(OMNISPACE_BRIDGE_RELOAD="PSG:orders;drop" bash bridge/central_sync.sh); code=$?
check "a malformed reload request is refused before any query" "$code $(echo "$out" | grep -c 'is not ORG:entity')" "1 1"
out=$(OMNISPACE_BRIDGE_RELOAD="PSG:customers" bash bridge/central_sync.sh); code=$?
check "a reload of an unknown entity is refused" "$code $(echo "$out" | grep -c 'is not ORG:entity')" "1 1"

# ---------------------------------------------------------------- ZPU (approved by migration 33): labels kept, 2023 dates load
$P -d $WH >/dev/null <<'SQL'
update omnispace_wh.order_line set loaded_at = now(),
  record = record || jsonb_build_object('data_label', case when source_order_line_id::int <= 1015 then 'sample' else 'real' end)
 where org_code = 'ZPU';
update omnispace_wh.order_line set order_ts = '2023-12-15T02:50:11.378Z',
  record = record || '{"order_ts":"2023-12-15T02:50:11.378Z"}'
 where org_code = 'ZPU' and source_order_line_id = '1001';
SQL
out=$(OMNISPACE_BRIDGE_ORGS="ZPU" bash bridge/central_sync.sh); code=$?
check "a ZPU run exits 0" "$code" 0
zpu() { q $C "select $1 from core.fact_sales_line f join org.organization o using (org_key) where o.org_code = 'ZPU'"; }
check "every ZPU sale line is copied" "$(zpu 'count(*)')" "$(q $WH "select count(*) from omnispace_wh.order_line where org_code = 'ZPU'")"
check "each line keeps its warehouse label (15 sample, 5 real)" \
  "$(zpu "count(*) filter (where data_label = 'sample') || ' ' || count(*) filter (where data_label = 'real')")" "15 5"
check "a sample order from 2023-12-15 loads on that day" "$(zpu "count(*) filter (where date_key = 20231215)")" 1
check "KPOP and PSG lines, which carry no label, keep none" \
  "$(q $C "select count(*) from core.fact_sales_line f join org.organization o using (org_key) where o.org_code <> 'ZPU' and data_label is not null")" 0
check "ZPU's connection shows a successful sync" \
  "$(q $C "select c.status from org.org_connection c join org.organization o using (org_key) where o.org_code = 'ZPU'")" ok

# ---------------------------------------------------------------- a batch left running blocks nothing for long
# Like the ones written by hand on 20 Dec 2026: status running, no pages, made-up counts, inserted with the batch
# guard trigger switched off (session_replication_role). A recent one is left alone.
$P -d $C >/dev/null <<'SQL'
set session_replication_role = replica;
insert into integration.sync_batch (batch_id, org_key, source_system_key, entity, run_type, status, updated_since,
  updated_until, records_received, records_accepted, records_processed, queued_at, started_at)
select '11111111-2024-4000-8000-000000000001', o.org_key, s.source_system_key, 'order_lines', 'backfill', 'running',
       '2024-01-01', '2026-12-20 23:59:59', 59329, 59329, 59329, now() - interval '2 hours', now() - interval '2 hours'
  from org.organization o join org.source_system s using (org_key) where o.org_code = 'PSG';
insert into integration.sync_batch (batch_id, org_key, source_system_key, entity, run_type, status, updated_since,
  updated_until, queued_at, started_at)
select '22222222-2024-4000-8000-000000000001', o.org_key, s.source_system_key, 'order_lines', 'backfill', 'running',
       '2024-01-01', '2026-12-20 23:59:59', now() - interval '5 minutes', now() - interval '5 minutes'
  from org.organization o join org.source_system s using (org_key) where o.org_code = 'KPOP';
SQL
$P -d $WH >/dev/null <<'SQL'
update omnispace_wh.order_line set quantity = 9, loaded_at = now(),
  record = record || jsonb_build_object('quantity', 9, 'source_updated_at', to_char(now() at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')),
  source_updated_at = now() where org_code = 'PSG' and source_order_line_id = '1004';
SQL
out=$(OMNISPACE_BRIDGE_ORGS="PSG" bash bridge/central_sync.sh); code=$?
check "a run with a batch left running for two hours still loads (exit 0)" "$code" 0
check "the abandoned batch is closed as failed with STALE_BATCH" \
  "$(q $C "select status || ' ' || failure_code from integration.sync_batch where batch_id = '11111111-2024-4000-8000-000000000001'")" "failed STALE_BATCH"
check "the closing is written to the sync log as a warning" \
  "$(q $C "select count(*) from integration.sync_log where event = 'sync.batch_closed_stale' and level = 'warning'")" 1
check "the new change behind it is loaded" \
  "$(q $C "select quantity from core.fact_sales_line where source_order_line_id = '1004' and org_key = (select org_key from org.organization where org_code = 'PSG')")" 9
check "a batch running for only five minutes is left alone" \
  "$(q $C "select status from integration.sync_batch where batch_id = '22222222-2024-4000-8000-000000000001'")" running
$P -d $C -c "update integration.sync_batch set status = 'cancelled', finished_at = now() where batch_id = '22222222-2024-4000-8000-000000000001'" >/dev/null

# ---------------------------------------------------------------- failures say what is wrong without leaking
out=$(OMNISPACE_CENTRAL_DSN="host=/nonexistent dbname=x" bash bridge/central_sync.sh); code=$?
check "an unreachable central database fails the run" "$code" 1
check "the failure names the secret to check, not the address" "$(echo "$out" | grep -c 'Check the OMNISPACE_CENTRAL_DSN secret')" 2
out=$(OMNISPACE_BRIDGE_ORGS="NEWCO" bash bridge/central_sync.sh); code=$?
check "an organization the central registry does not have is skipped and fails the run" \
  "$code $(echo "$out" | grep -c 'not registered')" "1 1"
out=$(OMNISPACE_BRIDGE_ORGS="kpop;drop" bash bridge/central_sync.sh); code=$?
check "an invalid organization code is refused before any query" "$code $(echo "$out" | grep -c 'not an organization code')" "1 1"

[ "${KEEP_DBS:-}" = 1 ] || $P -d postgres -c "drop database $WH" -c "drop database $C" >/dev/null
echo "Bridge checks: $pass passed, $fail failed"
[ $fail = 0 ] && echo "BRIDGE_TEST_PASSED" || echo "BRIDGE_TEST_FAILED"
exit $fail
