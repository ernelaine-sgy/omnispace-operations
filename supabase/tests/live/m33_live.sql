-- LIVE variant (generated from m33_approve_zpu.sql): no transaction wrapper; ends with a deliberate exception so the SQL tool rolls everything back
-- and returns the summary in the error text. Regenerate with scripts/make_live_tests.py; do not edit by hand.
-- Migration 33 acceptance tests: ZPU is approved (code ZPU, active, provisional, one source system, a connection row),
-- each fact keeps the record's data_label exactly as sent, and the calendar reaches back to 2023-01-01.
-- One transaction, ALWAYS rolled back.
grant omnispace_worker to current_user;
create temp table t_results (ok boolean, msg text);
create function pg_temp.chk(cond boolean, msg text) returns void language plpgsql as $$
begin insert into t_results values (coalesce(cond, false), msg); end $$;

select pg_temp.chk((select org_code = 'ZPU' and is_active and registry_status = 'provisional' and org_name = 'ZPU Computers PH'
                      from org.organization where org_name = 'ZPU Computers PH'),
                   'ZPU Computers PH is now ZPU, switched on, provisionally approved');
select pg_temp.chk(not exists (select 1 from org.organization where org_code = 'ZPU_PENDING'), 'the ZPU_PENDING placeholder code is gone');
select pg_temp.chk((select count(*) = 1 from org.source_system s join org.organization o using (org_key)
                     where o.org_code = 'ZPU' and s.system_code = 'ZPU_COMPUTERS' and not s.is_active and s.contract_version = '1.3'),
                   'ZPU has one source system (inactive, contract 1.3), like KPOP and PSG');
select pg_temp.chk((select count(*) = 1 from org.org_connection c join org.organization o using (org_key) where o.org_code = 'ZPU' and not c.is_enabled),
                   'ZPU has a connection row with the same defaults as the others');
select pg_temp.chk((select count(*) = 365 from core.dim_date where date_key between 20230101 and 20231231)
                   and (select min(date_key) = 20230101 and max(date_key) = 20281231 from core.dim_date),
                   'the calendar runs from 2023-01-01 to 2028-12-31');

create temp table s (name text primary key, val uuid);
insert into s select 'b', integration.open_batch(o.org_key, ss.source_system_key, 'order_lines', 'backfill', '2023-01-01', null, '2026-12-31')
  from org.organization o join org.source_system ss using (org_key) where o.org_code = 'ZPU';
insert into s select 'p', integration.open_batch(o.org_key, ss.source_system_key, 'products', 'backfill', '2023-01-01', null, '2026-12-31')
  from org.organization o join org.source_system ss using (org_key) where o.org_code = 'ZPU';
select integration.load_page((select val from s where name = 'p'), jsonb_build_object('entity', 'products', 'contract_version', '1.3', 'count', 1,
  'data', jsonb_build_array(jsonb_build_object('source_product_id', '1252', 'product_name', 'USB keyboard', 'list_price', '464.29',
    'unit_cost', '371.43', 'cost_basis', 'standard', 'is_active', true, 'source_updated_at', '2026-12-14T19:13:10.173Z'))));
create function pg_temp.line(id text, ts text, lbl text) returns jsonb language sql as $$
  select jsonb_strip_nulls(jsonb_build_object('source_order_id', id, 'source_order_line_id', id, 'line_no', 1, 'order_ts', ts,
    'order_status', 'Completed', 'source_status', 'Completed', 'source_product_id', '1252', 'quantity', 1, 'unit_price', '464.29',
    'discount_amount', '0.00', 'tax_amount', '55.71', 'shipping_fee', '0.00', 'unit_cost', '371.43', 'cost_basis', 'standard',
    'discount_basis', 'tracked', 'product_identity', 'known', 'currency_code', 'PHP', 'channel_type', 'Online',
    'payment_method', 'GCash', 'is_deleted', false, 'source_updated_at', '2026-12-14T19:13:10.173Z', 'data_label', lbl)) $$;
create temp table r as select integration.load_page((select val from s where name = 'b'), jsonb_build_object(
  'entity', 'order_lines', 'contract_version', '1.3', 'count', 4, 'data', jsonb_build_array(
    pg_temp.line('900001', '2023-12-15T02:50:11.378Z', 'sample'), pg_temp.line('1001', '2026-12-08T06:09:33.414Z', 'real'),
    pg_temp.line('1002', '2026-12-09T06:09:33.414Z', null), pg_temp.line('1003', '2026-12-10T06:09:33.414Z', 'Not A Label')))) as res;

create function pg_temp.lbl(id text) returns text language sql as $$
  select coalesce(data_label, '(none)') from core.fact_sales_line f join org.organization o using (org_key)
   where o.org_code = 'ZPU' and source_order_line_id = id $$;
select pg_temp.chk(pg_temp.lbl('900001') = 'sample', 'a sample order keeps its sample label');
select pg_temp.chk(pg_temp.lbl('1001') = 'real', 'a real order keeps its real label');
select pg_temp.chk(pg_temp.lbl('1002') = '(none)', 'a record with no label stores none (as KPOP and PSG records)');
select pg_temp.chk((select date_key = 20231215 from core.fact_sales_line where source_order_line_id = '900001'),
                   'an order from 2023-12-15 loads on that day');
select pg_temp.chk(pg_temp.lbl('1003') is null and exists (select 1 from integration.raw_record where source_id = '1003' and status = 'rejected'),
                   'a malformed label is set aside, not stored');
select pg_temp.chk((select (res ->> 'loaded')::int = 3 and (res ->> 'rejected')::int = 1 from r), 'the page summary counts 3 loaded and 1 rejected');
select pg_temp.chk((select count(*) = 6 from information_schema.columns where table_schema = 'core' and column_name = 'data_label'),
                   'sales, returns, inventory, expenses, targets and control totals all carry data_label');
select pg_temp.chk((select count(*) = 0 from pg_proc p where p.oid = 'integration._apply(text,smallint,uuid,jsonb)'::regprocedure
                     and (has_function_privilege('authenticated', p.oid, 'EXECUTE') or has_function_privilege('anon', p.oid, 'EXECUTE'))),
                   'the replaced loader function is still not callable by anon or authenticated');
do $$ begin
  insert into org.org_capability (org_key, contract_version, timezone, currency_code, order_time_precision, tax_basis, supports)
  select org_key, '1.3', 'Asia/Manila', 'PHP', 'datetime', 'exclusive', '{"returns":true,"expenses":true,"targets":false,"inventory_history":true,"channel":true}'
    from org.organization where org_code = 'ZPU';
  insert into t_results values (true, 'an approved ZPU may now have capabilities recorded (the pending guard no longer blocks it)');
exception when others then insert into t_results values (false, 'an approved ZPU may now have capabilities recorded: ' || sqlerrm);
end $$;

do $$
declare p int; f int; fl text;
begin
  select count(*) filter (where ok), count(*) filter (where not ok), coalesce(string_agg(msg, ' | ') filter (where not ok), 'none') into p, f, fl from t_results;
  raise exception 'LIVE_M33_RESULT passed=% failed=% failures=%', p, f, fl;
end $$;
