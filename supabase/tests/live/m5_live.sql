-- LIVE variant (generated from m5_reporting.sql): no transaction wrapper; ends with a deliberate exception so the SQL tool rolls everything back
-- and returns the summary in the error text. Regenerate with scripts/make_live_tests.py; do not edit by hand.
-- Milestone 5 acceptance tests: daily summaries, refresh, reporting views (20.7, 21.4, amendment A1) and the
-- allow-listed OLAP function. One transaction, ALWAYS rolled back. Every expected number below is worked out by hand.
grant omnispace_worker to current_user;

create temp table t_results (ok boolean, msg text);
create function pg_temp.chk(cond boolean, msg text) returns void language plpgsql as $$
begin insert into t_results values (coalesce(cond, false), msg); end $$;
create function pg_temp.run_as(p_uid uuid, p_aal text, stmt text, p_role text default 'authenticated') returns text
language plpgsql as $$
declare v text;
begin
  perform set_config('request.jwt.claims',
    case when p_uid is null then '' else json_build_object('sub', p_uid, 'aal', p_aal, 'role', p_role)::text end, true);
  begin
    execute format('set local role %I', p_role);
    execute stmt into v;
  exception when others then v := 'ERR:' || sqlstate || ':' || sqlerrm;
  end;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return coalesce(v, '<null>');
end $$;
create function pg_temp.w(stmt text) returns text language sql as $$ select pg_temp.run_as(null, '', stmt, 'omnispace_worker') $$;

create temp table k (name text primary key, val text);
insert into k values ('admin','dddddddd-0000-0000-0000-000000000001'), ('exec','dddddddd-0000-0000-0000-000000000002'),
                     ('pending','dddddddd-0000-0000-0000-000000000003');
insert into k select 'psg',  org_key::text from org.organization where org_code = 'PSG';
insert into k select 'kpop', org_key::text from org.organization where org_code = 'KPOP';
insert into k select 'psg_src',  source_system_key::text from org.source_system where system_code = 'PSG_PROGEAR';
insert into k select 'kpop_src', source_system_key::text from org.source_system where system_code = 'KPOP_HAVEN';
create function pg_temp.k(n text) returns text language sql as $$ select val from k where name = n $$;
create function pg_temp.uid(n text) returns uuid language sql as $$ select val::uuid from k where name = n $$;
insert into auth.users (id, email) select val::uuid, name || '@m5.test' from k where name in ('admin','exec','pending');
update app.profiles set is_active = true, role = 'super_admin' where id = pg_temp.uid('admin');
update app.profiles set is_active = true where id = pg_temp.uid('exec');

-- A running batch for (org, entity), created as the worker would (queued -> running).
create function pg_temp.batch(org text, ent text) returns uuid language plpgsql as $$
declare b uuid;
begin
  insert into integration.sync_batch (org_key, source_system_key, entity, run_type, updated_since, updated_until)
  values (pg_temp.k(org)::smallint, pg_temp.k(org || '_src')::smallint, ent, 'incremental',
          '2026-01-01T00:00:00Z', '2026-12-31T00:00:00Z') returning batch_id into b;
  update integration.sync_batch set status = 'running', started_at = now() where batch_id = b;
  return b;
end $$;
-- Close a batch the way the runner will: partial when anything was rejected, else succeeded.
create function pg_temp.finish(b uuid) returns text language plpgsql as $$
declare s text;
begin
  update integration.sync_batch set status = case when records_rejected > 0 then 'partial' else 'succeeded' end,
         finished_at = now() where batch_id = b returning status into s;
  return s;
end $$;
create function pg_temp.page(ent text, data jsonb) returns jsonb language sql as $$
  select jsonb_build_object('entity', ent, 'contract_version', '1.3', 'generated_at', '2026-12-13T00:00:00.000Z',
    'updated_since', '2026-01-01T00:00:00.000Z', 'updated_until', '2026-12-31T00:00:00.000Z', 'after_key', null,
    'count', jsonb_array_length(data), 'next', null, 'data', data) $$;
-- load as the worker; returns the summary (or ERR:...)
create function pg_temp.load(b uuid, pg jsonb) returns jsonb language plpgsql as $$
declare v text;
begin
  v := pg_temp.w(format('select integration.load_page(%L::uuid, %L::jsonb)::text', b, pg));
  if v like 'ERR:%' then return jsonb_build_object('error', v); end if;
  return v::jsonb;
end $$;
-- a valid PSG order line; o overrides fields
create function pg_temp.ol(line_id text, order_id text, line_no int, o jsonb default '{}') returns jsonb language sql as $$
  select jsonb_build_object('organization_code', 'PSG', 'source_order_id', order_id, 'source_order_line_id', line_id,
    'line_no', line_no, 'order_ts', '2026-11-20T02:00:00.000Z', 'order_status', 'Completed', 'channel_type', 'Walk-in',
    'platform', null, 'region', 'Western Visayas', 'province', 'Negros Occidental', 'city', 'Bacolod City',
    'payment_method', 'GCash', 'customer_ref', 'CUST-1', 'source_product_id', 'P-1', 'quantity', 2,
    'unit_price', '500.00', 'discount_amount', '100.00', 'tax_amount', '0.00', 'shipping_fee', '0.00',
    'unit_cost', '300.00', 'cost_basis', 'standard', 'currency_code', 'PHP',
    'source_updated_at', '2026-11-20T02:00:00.000Z', 'discount_basis', 'tracked') || o $$;
create function pg_temp.line(line_id text) returns core.fact_sales_line language sql as $$
  select * from core.fact_sales_line where org_key = pg_temp.k('psg')::smallint and source_order_line_id = line_id $$;
create temp table s (name text primary key, val jsonb);
create function pg_temp.keep(n text, v jsonb) returns jsonb language sql as $$
  insert into s values (n, v) on conflict (name) do update set val = excluded.val returning val $$;

-- KPOP order line
create function pg_temp.kl(line_id text, order_id text, o jsonb default '{}') returns jsonb language sql as $$
  select pg_temp.ol(line_id, order_id, 1, '{"organization_code":"KPOP","unit_cost":null,"cost_basis":"not_tracked","discount_basis":"not_tracked","channel_type":null,"unit_price":"300.00","quantity":1,"discount_amount":"0.00","source_product_id":"K-1"}'::jsonb || o) $$;
create function pg_temp.run(org text, ent text, data jsonb) returns jsonb language plpgsql as $$
declare b uuid; r jsonb;
begin b := pg_temp.batch(org, ent); r := pg_temp.load(b, pg_temp.page(ent, data)); perform pg_temp.finish(b); return r; end $$;
create function pg_temp.refresh() returns jsonb language sql as $$ select pg_temp.w('select reporting.refresh_changed()::text')::jsonb $$;
create function pg_temp.olap(who text, dims text, meas text, mode text, filters text default '{}', lim int default 1000) returns text
language sql as $$ select pg_temp.run_as(pg_temp.uid(who), 'aal1',
  format('select api.olap(%L::text[], %L::text[], %L, %L::date, %L::date, %L::jsonb, %s)::text', dims, meas, mode, '2026-11-01', '2026-12-31', filters, lim)) $$;
create function pg_temp.psg() returns smallint language sql as $$ select pg_temp.k('psg')::smallint $$;
create function pg_temp.kpop() returns smallint language sql as $$ select pg_temp.k('kpop')::smallint $$;

-- ============ data (PSG and KPOP) ============
select pg_temp.run('psg', 'products', jsonb_build_array(
  jsonb_build_object('source_product_id','P-1','product_name','Runner X','category','Shoes','brand','Fleet','list_price','500.00',
    'unit_cost','300.00','cost_basis','standard','is_active',true,'source_updated_at','2026-11-01T00:00:00.000Z'),
  jsonb_build_object('source_product_id','P-2','product_name','Mystery ball','list_price','1000.00','unit_cost',null,
    'cost_basis','not_tracked','is_active',true,'source_updated_at','2026-11-01T00:00:00.000Z')));
-- 2026-11-20 (Manila): O1 = L1 (2 x 500 - 100 = 900, cost 300) + L4 (1 x 500, cost 300), Walk-in; O2 = L2 (P-2, 1000, no cost), Online;
--                       O3 = L3 Pending (500): must not count. 2026-11-21: O4 = L5 (1 x 500, cost 300), no channel -> Unmapped.
select pg_temp.run('psg', 'order_lines', jsonb_build_array(
  pg_temp.ol('L1', 'O1', 1),
  pg_temp.ol('L4', 'O1', 2, '{"quantity":1,"discount_amount":"0.00"}'),
  pg_temp.ol('L2', 'O2', 1, '{"source_product_id":"P-2","unit_price":"1000.00","quantity":1,"discount_amount":"0.00","unit_cost":null,"cost_basis":"not_tracked","channel_type":"Online"}'),
  pg_temp.ol('L3', 'O3', 1, '{"order_status":"Pending","quantity":1,"discount_amount":"0.00"}'),
  pg_temp.ol('L5', 'O4', 1, '{"quantity":1,"discount_amount":"0.00","channel_type":null,"order_ts":"2026-11-21T02:00:00.000Z"}')));
select pg_temp.run('kpop', 'order_lines', jsonb_build_array(pg_temp.kl('K1', 'KO1')));
select pg_temp.run('psg', 'returns', jsonb_build_array(
  jsonb_build_object('source_return_id','R1','source_return_line_id','RL1','source_order_id','O1','source_order_line_id','L1',
    'source_product_id','P-1','return_quantity',1,'refund_amount','400.00','tax_refunded','0.00',
    'returned_at','2026-11-25T03:00:00.000Z','currency_code','PHP','source_updated_at','2026-11-25T03:00:00.000Z')));
select pg_temp.run('psg', 'expenses', jsonb_build_array(
  jsonb_build_object('source_expense_id','E1','expense_date','2026-11-20','category','Rent','amount','1000.00','tax_amount','0.00',
    'currency_code','PHP','source_updated_at','2026-11-20T00:00:00.000Z')));
select pg_temp.run('psg', 'targets', jsonb_build_array(
  jsonb_build_object('source_target_id','T1','target_month','2026-11','metric','net_sales','target_amount','5000.00',
    'currency_code','PHP','source_updated_at','2026-10-01T00:00:00.000Z')));
select pg_temp.run('psg', 'inventory_snapshots', jsonb_build_array(
  jsonb_build_object('snapshot_date','2026-12-01','source_product_id','P-1','quantity_on_hand',7,'reorder_level',5,
    'unit_cost','300.00','cost_basis','standard','currency_code','PHP','source_updated_at','2026-12-01T15:59:00.000Z'),
  jsonb_build_object('snapshot_date','2026-12-01','source_product_id','P-2','quantity_on_hand',0,'unit_cost',null,
    'cost_basis','not_tracked','currency_code','PHP','source_updated_at','2026-12-01T15:59:00.000Z')));
insert into core.fact_adjustment (org_key, date_key, measure, amount_php, reason, created_by)
  values (pg_temp.psg(), 20261120, 'net_sales', 10.00, 'late cash sale', pg_temp.uid('admin'));
create function pg_temp.oc(org smallint, dk int, ct text) returns reporting.daily_org_channel language sql as $$
  select oc.* from reporting.daily_org_channel oc join core.dim_channel c using (channel_key)
   where oc.org_key = org and oc.date_key = dk and c.channel_type = ct $$;
create function pg_temp.kpi(org smallint, dk int) returns reporting.v_daily_kpis language sql as $$
  select * from reporting.v_daily_kpis where org_key = org and date_key = dk $$;

-- ============ 1. Refresh ============
select pg_temp.keep('ref1', pg_temp.refresh());
select pg_temp.chk((select (val ->> 'dates')::int >= 5 from s where name = 'ref1'), 'refresh rebuilds every marked date');
select pg_temp.chk((select count(*) = 0 from integration.changed_date), 'the changed-date queue is empty after a refresh');
select pg_temp.chk((select orders = 1 and lines = 2 and units = 3 and net_sales_php = 1400 and costed_lines = 2 and net_sales_costed_php = 1400
                       and cogs_php = 900 and gross_profit_php = 500 from pg_temp.oc(pg_temp.psg(), 20261120, 'Walk-in')),
                   'Walk-in 2026-11-20: 1 order, 2 lines, 3 units, net 1,400, COGS 900, gross profit 500');
select pg_temp.chk((select orders = 1 and net_sales_php = 1000 and costed_lines = 0 and net_sales_costed_php = 0 and cogs_php is null and gross_profit_php is null
                     from pg_temp.oc(pg_temp.psg(), 20261120, 'Online')),
                   'a channel-day with no cost has COGS and gross profit NULL, never 0 (A1)');
select pg_temp.chk((select sum(net_sales_php) = 2400 from reporting.daily_org_channel where org_key = pg_temp.psg() and date_key = 20261120),
                   'Pending orders are not counted (net sales 2,400, not 2,900)');
select pg_temp.chk((select net_sales_php = 500 from pg_temp.oc(pg_temp.psg(), 20261121, 'Unmapped')), 'a line without a channel is summarized under Unmapped');
select pg_temp.chk((select units = 1 and refund_php = 400 from reporting.daily_returns where org_key = pg_temp.psg() and date_key = 20261125), 'daily returns summary');
select pg_temp.chk((select amount_php = 1000 from reporting.daily_expenses where org_key = pg_temp.psg() and date_key = 20261120), 'daily expenses summary');
select pg_temp.chk((select sum(net_sales_php) from reporting.daily_org_channel where org_key = pg_temp.psg())
                 = (select sum(f.net_sales_php) from core.fact_sales_line f join core.dim_order_status st using (status_key)
                     where f.org_key = pg_temp.psg() and st.status_name = 'Completed'),
                   'summary net sales equal the Completed fact lines (21.4 validation)');
select pg_temp.chk((select sum(units) = 4 from reporting.daily_product_sales where org_key = pg_temp.psg() and product_key =
                     (select product_key from core.dim_product where source_product_id = 'P-1')), 'product summary: P-1 sold 4 units');

-- ============ 2. v_daily_kpis (adjustments included, A1) ============
select pg_temp.chk((select net_sales_php = 2410 and total_php = 2410 and orders = 2 and adjustment_entries = 1 from pg_temp.kpi(pg_temp.psg(), 20261120)),
                   'daily KPIs include the Super Admin adjustment (2,400 + 10 = 2,410)');
select pg_temp.chk((select cost_coverage_pct = 58.3 and cogs_php = 900 and gross_profit_php = 500 and gross_margin_pct = 35.71
                     from pg_temp.kpi(pg_temp.psg(), 20261120)),
                   'cost coverage 58.3%; margin = gross profit / costed net sales = 500 / 1,400 = 35.71%');
select pg_temp.chk((select expenses_php = 1000 and operating_profit_php = -500 from pg_temp.kpi(pg_temp.psg(), 20261120)),
                   'operating profit = gross profit - expenses = 500 - 1,000');
select pg_temp.chk((select net_sales_php = 300 and cost_coverage_pct = 0 and cogs_php is null and gross_profit_php is null and gross_margin_pct is null
                       and operating_profit_php is null from pg_temp.kpi(pg_temp.kpop(), 20261120)),
                   'KpopHAVEN (no cost tracked): revenue counted, coverage 0%, every cost measure NULL, never 0');
select pg_temp.chk((select refund_php = 400 and returned_units = 1 and orders = 0 from pg_temp.kpi(pg_temp.psg(), 20261125)),
                   'a day with only a return still has a KPI row');

-- ============ 3. Targets, channel share, inventory ============
-- From migration 57 the actual is net sales after returns (the dashboards' definition): 2,910 - the 400 refund of 25 Nov.
select pg_temp.chk((select case when to_regclass('reporting.financial_policy') is null then actual = 2910 and attainment_pct = 58.2
                                else actual = 2510 and attainment_pct = 50.2 end
                      from reporting.v_target_vs_actual where org_key = pg_temp.psg() and metric = 'net_sales'),
                   'target attainment = 2,910 / 5,000 = 58.2% (after returns from migration 57: 2,510 / 5,000 = 50.2%)');
select pg_temp.chk((select count(*) = 0 from reporting.v_target_vs_actual where org_key = pg_temp.kpop()), 'a month with no target shows no attainment');
select pg_temp.chk((select array_agg(channel_type || '=' || orders || '/' || orders_share_pct || '/' || net_sales_share_pct order by channel_type)
                       = array['Online=1/33.33/34.48','Unmapped=1/33.33/17.24','Walk-in=1/33.33/48.28']
                     from reporting.v_channel_share_monthly where org_key = pg_temp.psg() and year_month = '2026-11'),
                   'channel share by orders and by net sales (1,000 / 500 / 1,400 of 2,900)');
select pg_temp.chk((select abs(sum(net_sales_share_pct) - 100) <= 0.03 and abs(sum(orders_share_pct) - 100) <= 0.03
                     from reporting.v_channel_share_monthly where org_key = pg_temp.psg() and year_month = '2026-11'), 'shares add to 100%');
select pg_temp.chk((select count(*) = 3 and sum(orders_share_pct) filter (where channel_type <> 'Unmapped') = 0
                     from reporting.v_channel_share_monthly where org_key = pg_temp.kpop() and year_month = '2026-11'),
                   'a channel with no sales shows 0%, not missing');
select pg_temp.chk((select net_sales_php = 800 from reporting.v_channel_share_monthly_company where year_month = '2026-11' and channel_type = 'Unmapped')
                   and (select count(*) = 3 from reporting.v_channel_share_monthly_company where year_month = '2026-11'),
                   'company-wide channel share combines the organizations (Unmapped: PSG 500 + KPOP 300 = 800)');
select pg_temp.chk((select stock_status = 'In stock' and units_sold_30d = 4 and days_of_inventory = 52.5 and suggested_replenishment = 3 and inventory_value_php = 2100
                     from reporting.v_inventory_current where source_product_id = 'P-1'),
                   'inventory: 7 on hand, 4 sold in 30 days -> 52.5 days; replenish max(0, 2 x 5 - 7) = 3');
select pg_temp.chk((select stock_status = 'Out of stock' and reorder_level_missing and suggested_replenishment is null and inventory_value_php is null
                     from reporting.v_inventory_current where source_product_id = 'P-2'),
                   'out of stock; no reorder level flagged separately; no cost -> no value (not 0)');
select pg_temp.chk((select count(*) = 0 from reporting.v_inventory_current where org_key = pg_temp.kpop()),
                   'no inventory rows are invented for an organization that sent no snapshots');

-- ============ 4. Corrections flow through, refresh is repeatable ============
select pg_temp.run('psg', 'order_lines', jsonb_build_array(
  pg_temp.ol('L1', 'O1', 1, '{"quantity":3,"source_updated_at":"2026-11-22T00:00:00.000Z"}'),
  jsonb_build_object('source_order_id','O1','source_order_line_id','L4','line_no',2,'is_deleted',true,'source_updated_at','2026-11-22T00:00:00.000Z')));
select pg_temp.refresh();
select pg_temp.chk((select lines = 1 and units = 3 and net_sales_php = 1400 from pg_temp.oc(pg_temp.psg(), 20261120, 'Walk-in')),
                   'a correction and a deletion are reflected after the refresh (3 x 500 - 100 = 1,400, one line)');
create function pg_temp.summ_md5() returns text language sql as $$
  select md5(string_agg(row(date_key, org_key, channel_key, orders, lines, units, net_sales_php, costed_lines, cogs_php, gross_profit_php)::text, ','
                        order by org_key, date_key, channel_key)) from reporting.daily_org_channel $$;
select pg_temp.keep('md5a', to_jsonb(pg_temp.summ_md5()));
select pg_temp.chk((pg_temp.refresh() ->> 'dates')::int = 0, 'refreshing with an empty queue does nothing');
select pg_temp.w(format('select reporting.rebuild_all(%s)::text', pg_temp.psg()));
select pg_temp.chk(pg_temp.summ_md5() = (select val #>> '{}' from s where name = 'md5a'),
                   'a full rebuild gives exactly the same summaries as the incremental refresh');

-- ============ 5. OLAP ============
-- Completed now: PSG L1 (1,400) + L2 (1,000) + L5 (500) = 2,900; KPOP K1 300. Company 3,200.
select pg_temp.keep('o1', pg_temp.olap('exec', '{organization}', '{net_sales,orders,cost_coverage_pct,gross_margin_pct}', 'group')::jsonb);
select pg_temp.chk((select val -> 'rows' = '[{"organization":"KPOP","net_sales":300.00,"orders":1,"cost_coverage_pct":0.0,"gross_margin_pct":null},
                                          {"organization":"PSG","net_sales":2900.00,"orders":3,"cost_coverage_pct":65.5,"gross_margin_pct":36.84}]'::jsonb
                     from s where name = 'o1'),
                   'group by organization: KPOP margin NULL (A1); PSG coverage 1,900 / 2,900 = 65.5%, margin (L1 500 + L5 200) / 1,900 = 36.84%');
select pg_temp.keep('o2', pg_temp.olap('exec', '{organization,channel}', '{net_sales}', 'rollup')::jsonb);
select pg_temp.chk((select count(*) = 1 and bool_and((r ->> 'net_sales')::numeric = 3200) from s, jsonb_array_elements(val -> 'rows') r
                     where name = 'o2' and (r ->> 'organization_is_total')::boolean and (r ->> 'channel_is_total')::boolean),
                   'rollup: one grand-total row, flagged, equal to the company total 3,200');
select pg_temp.chk((select count(*) = 2 from s, jsonb_array_elements(val -> 'rows') r
                     where name = 'o2' and not (r ->> 'organization_is_total')::boolean and (r ->> 'channel_is_total')::boolean),
                   'rollup: one subtotal per organization');
select pg_temp.chk((select count(*) filter (where (r ->> 'channel_is_total')::boolean) = 0 from s, jsonb_array_elements(val -> 'rows') r
                     where name = 'o2' and r ->> 'channel' = 'Unmapped'), 'a real Unmapped value is never flagged as a total');
select pg_temp.keep('o3', pg_temp.olap('exec', '{channel,month}', '{net_sales}', 'cube')::jsonb);
select pg_temp.chk((select (val ->> 'row_count')::int = 8 from s where name = 'o3'),
                   'cube over channel x month (one month): 3 detail + 3 per-channel totals + 1 per-month total + 1 grand total = 8 rows');
select pg_temp.keep('o4', pg_temp.olap('exec', '{organization}', '{net_sales}', 'group', '{"organization":["PSG"]}')::jsonb);
select pg_temp.chk((select jsonb_array_length(val -> 'rows') = 1 and val -> 'rows' -> 0 ->> 'organization' = 'PSG' from s where name = 'o4'),
                   'slice: a filter on organization returns only PSG');
select pg_temp.chk((select (pg_temp.olap('exec', '{organization}', '{net_sales}', 'group', '{"organization":["PSG''); drop table core.dim_date; --"]}')::jsonb ->> 'row_count') = '0')
                   and (select count(*) >= 1827 from core.dim_date), 'a hostile filter VALUE is just data: no match, nothing executed');
select pg_temp.chk(pg_temp.olap('exec', '{organization}', '{"net_sales) from core.dim_date; --"}', 'group') like 'ERR:PT400:UNKNOWN_MEASURE%',
                   'a hostile measure name is refused (allow-list)');
select pg_temp.chk(pg_temp.olap('exec', '{"organization\"; drop table x; --"}', '{net_sales}', 'group') like 'ERR:PT400:UNKNOWN_DIMENSION%',
                   'a hostile dimension name is refused (allow-list)');
select pg_temp.chk(pg_temp.olap('exec', '{organization}', '{net_sales}', 'group', '{"org_code = org_code or 1=1 --":["x"]}') like 'ERR:PT400:UNKNOWN_FILTER_DIMENSION%',
                   'a hostile filter key is refused (allow-list)');
select pg_temp.chk(pg_temp.olap('exec', '{organization}', '{net_sales}', 'pivot') like 'ERR:PT400:BAD_MODE%', 'unknown mode refused');
select pg_temp.chk(pg_temp.olap('exec', '{organization,organization}', '{net_sales}', 'group') like 'ERR:PT400:DUPLICATE_NAME%', 'duplicate dimension refused');
select pg_temp.chk((select val ->> 'truncated' = 'true' and (val ->> 'row_count')::int = 1
                     from (select pg_temp.olap('exec', '{organization}', '{net_sales}', 'group', '{}', 1)::jsonb as val) x),
                   'the row limit is enforced and reported (truncated = true)');
select pg_temp.chk(pg_temp.olap('pending', '{organization}', '{net_sales}', 'group') like 'ERR:PT403:NOT_ACTIVE%', 'an inactive user cannot run OLAP queries');
select pg_temp.chk(pg_temp.run_as(null, '', 'select api.olap(''{organization}'', ''{net_sales}'', ''group'', ''2026-11-01'', ''2026-12-31'')::text', 'anon') like 'ERR:42501%',
                   'anon cannot run OLAP queries');
select pg_temp.chk((select prosecdef = false from pg_proc where oid = 'api.olap(text[],text[],text,date,date,jsonb,int)'::regprocedure),
                   'OLAP runs with the caller''s rights (RLS applies), not the owner''s');

-- ============ 6. Who can read and write the reporting layer ============
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', format('select net_sales_php::text from api.v_daily_kpis where org_key = %s and date_key = 20261120', pg_temp.psg())) = '2410.00',
                   'an active Executive reads daily KPIs through the api view');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('pending'), 'aal1', 'select count(*)::text from api.v_daily_kpis') = '0', 'an inactive user sees no KPIs');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('pending'), 'aal1', 'select ((select count(*) from reporting.daily_org_channel) + (select count(*) from reporting.daily_product_sales)
                     + (select count(*) from reporting.daily_returns) + (select count(*) from reporting.daily_expenses))::text') = '0'
               and (select count(*) > 0 from reporting.daily_org_channel) and (select count(*) > 0 from reporting.daily_product_sales)
               and (select count(*) > 0 from reporting.daily_returns) and (select count(*) > 0 from reporting.daily_expenses),
                   'an inactive user reads 0 rows from every summary table directly (while each table has rows)');
select pg_temp.chk(pg_temp.run_as(null, '', 'select count(*)::text from reporting.daily_org_channel', 'anon') like 'ERR:42501%', 'anon cannot read summaries');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', 'delete from reporting.daily_org_channel returning 1') like 'ERR:42501%',
                   'not even a Super Admin can edit a summary directly');
select pg_temp.chk(has_function_privilege('omnispace_worker', 'reporting.refresh_changed()', 'execute')
               and not has_function_privilege('authenticated', 'reporting.refresh_changed()', 'execute'), 'only the worker can refresh summaries');
select pg_temp.chk((select count(*) = 0 from pg_class c join pg_namespace n on n.oid = c.relnamespace
                     where n.nspname = 'reporting' and c.relkind in ('r','p') and not c.relrowsecurity), 'every reporting table has RLS enabled');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', 'select count(*)::text from reporting.v_quarantine') = '0'
               and pg_temp.run_as(pg_temp.uid('admin'), 'aal1', 'select count(*)::text from reporting.v_quarantine') = pg_temp.run_as(pg_temp.uid('admin'), 'aal1', 'select count(*)::text from integration.quarantine_record'),
                   'the quarantine view is Super Admin only');

do $$
declare p int; f int; fl text;
begin
  select count(*) filter (where ok), count(*) filter (where not ok), coalesce(string_agg(msg, ' | ') filter (where not ok), 'none') into p, f, fl from t_results;
  raise exception 'LIVE_M5_RESULT passed=% failed=% failures=%', p, f, fl;
end $$;
