-- Migrations 40 to 42 acceptance tests: KPI dictionary, net sales after returns, category map, period KPIs, profit bridge,
-- drill-through, insight rules, actions and notifications. One transaction, ALWAYS rolled back. Every expected
-- number is worked out by hand in the comments next to the fixture.
begin;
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
insert into auth.users (id, email) select val::uuid, name || '@m40.test' from k where name in ('admin','exec','pending');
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
create function pg_temp.j(who text, stmt text, aal text default 'aal1') returns jsonb language plpgsql as $$
declare v text;
begin
  v := pg_temp.run_as(pg_temp.uid(who), aal, stmt);
  if v like 'ERR:%' then return jsonb_build_object('error', v); end if;
  return v::jsonb;
end $$;
-- a fourth account: active Executive, used to check that notifications are private
insert into k values ('exec2','dddddddd-0000-0000-0000-000000000004');
insert into auth.users (id, email) values (pg_temp.uid('exec2'), 'exec2@m40.test');
update app.profiles set is_active = true, full_name = 'Second Executive' where id = pg_temp.uid('exec2');
update app.profiles set full_name = 'Ana Executive' where id = pg_temp.uid('exec');

-- ============ fixture (PSG) ============
-- Prior window (4 to 31 Oct 2026): 10 x Runner X at 500 (cost 300) on 4 Oct, 10 x Match Ball at 100 (cost 50) on 20 Oct.
--   units 20, gross 6000, discounts 0, cost 3500, refunds 0 -> gross profit 2500, net sales 6000, margin 41.67%.
-- Current window (1 to 28 Nov): 5 x Runner X at 480 less 100 on 1 Nov (cost 1500); 4 x Match Ball at 100 on 28 Nov (cost 200);
--   1 Runner X returned on 10 Nov for 380, restocked unknown -> cost 300 comes back.
--   units 9, gross 2800, discounts 100, cost 1700, refunds 380, reversal 300 -> gross profit 920, net sales 2320, margin 39.66%.
-- Bridge: volume (9-20)*(300-175) = -1375; price and mix 2800 - 9*300 = 100; cost -(1700 - 9*175) = -125; discounts -100;
--   returns -380 + 300 = -80. Sum -1580 = 920 - 2500.
select pg_temp.run('psg', 'products', jsonb_build_array(
  jsonb_build_object('source_product_id','P-1','product_name','Runner X','category','Footwear','subcategory','Running Shoes','brand','Fleet',
    'list_price','500.00','unit_cost','300.00','cost_basis','standard','is_active',true,'source_updated_at','2026-11-15T00:00:00.000Z'),
  jsonb_build_object('source_product_id','P-2','product_name','Match Ball','category','Balls','subcategory','Football','brand','KickPro',
    'list_price','100.00','unit_cost','50.00','cost_basis','standard','is_active',true,'source_updated_at','2026-11-15T00:00:00.000Z')));
select pg_temp.run('psg', 'order_lines', jsonb_build_array(
  pg_temp.ol('LA', 'OA', 1, '{"quantity":10,"unit_price":"500.00","discount_amount":"0.00","unit_cost":"300.00","order_ts":"2026-10-04T02:00:00.000Z","customer_ref":"CUST-SECRET-1"}'),
  pg_temp.ol('LB', 'OB', 1, '{"source_product_id":"P-2","quantity":10,"unit_price":"100.00","discount_amount":"0.00","unit_cost":"50.00","order_ts":"2026-10-20T02:00:00.000Z"}'),
  pg_temp.ol('LC', 'OC', 1, '{"quantity":5,"unit_price":"480.00","discount_amount":"100.00","unit_cost":"300.00","order_ts":"2026-11-01T02:00:00.000Z","customer_ref":"CUST-SECRET-1"}'),
  pg_temp.ol('LD', 'OD', 1, '{"source_product_id":"P-2","quantity":4,"unit_price":"100.00","discount_amount":"0.00","unit_cost":"50.00","order_ts":"2026-11-28T02:00:00.000Z","channel_type":"Online"}')));
select pg_temp.run('psg', 'returns', jsonb_build_array(
  jsonb_build_object('source_return_id','R1','source_return_line_id','RL1','source_order_id','OC','source_order_line_id','LC',
    'source_product_id','P-1','return_quantity',1,'refund_amount','380.00','tax_refunded','0.00','reason','Defective item',
    'returned_at','2026-11-10T03:00:00.000Z','currency_code','PHP','source_updated_at','2026-11-10T03:00:00.000Z')));
select pg_temp.run('psg', 'targets', jsonb_build_array(
  jsonb_build_object('source_target_id','T-NOV','target_month','2026-11','metric','net_sales','target_amount','10000.00',
    'currency_code','PHP','source_updated_at','2026-10-01T00:00:00.000Z')));
-- Stock on 28 Nov: Runner X 1 left (sold 5 in the 30 days -> 6 days of cover); Match Ball 200 left at 50 (sold 4 -> 1500 days).
select pg_temp.run('psg', 'inventory_snapshots', jsonb_build_array(
  jsonb_build_object('snapshot_date','2026-11-28','source_product_id','P-1','quantity_on_hand',1,'reorder_level',2,
    'unit_cost','300.00','cost_basis','standard','currency_code','PHP','source_updated_at','2026-11-28T15:00:00.000Z'),
  jsonb_build_object('snapshot_date','2026-11-28','source_product_id','P-2','quantity_on_hand',200,'reorder_level',5,
    'unit_cost','50.00','cost_basis','standard','currency_code','PHP','source_updated_at','2026-11-28T15:00:00.000Z')));
select pg_temp.refresh();

-- ============ KPI dictionary ============
select pg_temp.chk((select count(*) from reporting.metric_definition) >= 20 and
                   (select count(*) from reporting.metric_definition where not available and missing_data is not null)
                     = case when to_regclass('reporting.financial_policy') is null then 3 else 5 end,   -- migration 57 adds allowances and net profit
                   'the KPI dictionary lists every spec measure; the ones the stores cannot feed yet say what is missing');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', 'select count(*)::text from api.v_metric_definitions') =
                   (select count(*)::text from reporting.metric_definition), 'Executives read the dictionary');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('pending'), 'aal1', 'select count(*)::text from api.v_metric_definitions') = '0',
                   'an inactive account reads nothing from the dictionary');

-- ============ net sales after returns ============
select pg_temp.chk((select (net_sales_after_returns_php, refund_php, cost_reversal_php, gross_profit_after_returns_php)
                      = (-380.00::numeric, 380.00::numeric, 300.00::numeric, -80.00::numeric)
                      from reporting.v_daily_kpis where org_key = pg_temp.psg() and full_date = '2026-11-10'),
                   'a return day: net sales -380, cost back 300, gross profit -80');
select pg_temp.chk((select (net_sales_php, net_sales_after_returns_php) = (2300.00::numeric, 2300.00::numeric)
                      from reporting.v_daily_kpis where org_key = pg_temp.psg() and full_date = '2026-11-01'),
                   'a sales day without returns is unchanged');
select pg_temp.chk((select (units, refund_php, cost_reversal_php) = (1, 380.00::numeric, 300.00::numeric)
                      from reporting.daily_product_returns where org_key = pg_temp.psg()), 'returns are summarised per product');
-- not restocked: no cost comes back
select pg_temp.run('psg', 'returns', jsonb_build_array(
  jsonb_build_object('source_return_id','R2','source_return_line_id','RL2','source_order_id','OC','source_order_line_id','LC',
    'source_product_id','P-1','return_quantity',1,'refund_amount','380.00','tax_refunded','0.00','restocked',false,
    'returned_at','2026-12-02T03:00:00.000Z','currency_code','PHP','source_updated_at','2026-12-02T03:00:00.000Z')));
select pg_temp.refresh();
select pg_temp.chk((select cost_reversal_php from reporting.v_daily_kpis where org_key = pg_temp.psg() and full_date = '2026-12-02') = 0,
                   'a return marked not restocked brings no cost back');

-- ============ category map ============
select pg_temp.chk((select count(*) from reporting.v_sales_lines where org_key = pg_temp.psg() and category = 'Unmapped') = 4,
                   'before mapping, the store''s labels sit under Unmapped');
-- The MFA requirement this file once checked here was removed by migration 47 (see m2_auth.sql), so this checks a
-- Super Admin call that must fail on its own merits; it holds with or without migration 47 (the rollback test runs
-- this file on migrations 1 to 42).
select pg_temp.chk(pg_temp.j('admin', $q$select api.admin_map_category('NOPE','Footwear','Footwear')::text$q$, 'aal2') ->> 'error' like '%UNKNOWN_ORGANIZATION%',
                   'mapping a category for an unknown organization is refused');
select pg_temp.chk(pg_temp.j('exec', $q$select api.admin_map_category('PSG','Footwear','Footwear')::text$q$, 'aal2') ->> 'error' like '%FORBIDDEN%',
                   'an Executive cannot change the category map');
select pg_temp.chk((pg_temp.j('admin', $q$select api.admin_map_category('PSG','Footwear','Footwear')::text$q$, 'aal2') ->> 'products_moved')::int = 1
               and (pg_temp.j('admin', $q$select api.admin_map_category('PSG','Balls','Balls')::text$q$, 'aal2') ->> 'products_moved')::int = 1,
                   'mapping moves each product to its category (Runner X, Match Ball)');
select pg_temp.chk((select string_agg(distinct department || '/' || category || '/' || subcategory, ',' order by department || '/' || category || '/' || subcategory)
                      from reporting.v_sales_lines where org_key = pg_temp.psg()) = 'Sports/Balls/Football,Sports/Footwear/Running Shoes',
                   'facts now roll up Sports > category > the store''s own subcategory');
select pg_temp.chk((select count(*) from audit.audit_log where action = 'warehouse.category_mapped') = 2, 'each mapping is audited');
select pg_temp.run('psg', 'products', jsonb_build_array(
  jsonb_build_object('source_product_id','P-3','product_name','Trail Shoe','category','Footwear','subcategory','Trail','brand','Fleet',
    'list_price','900.00','unit_cost','500.00','cost_basis','standard','is_active',true,'source_updated_at','2026-11-01T00:00:00.000Z')));
select pg_temp.chk((select c.category_name from core.dim_product p join core.dim_subcategory s using (subcategory_key)
                      join core.dim_category c on c.category_key = s.category_key where p.source_product_id = 'P-3') = 'Footwear',
                   'a new product with a mapped label loads straight into its category');

-- ============ period KPIs ============
select pg_temp.keep('kpi', pg_temp.j('exec', $q$select api.kpi_summary_v1('2026-11-01','2026-11-28', array['PSG'])::text$q$));
select pg_temp.chk((select val #> '{rows,0}' from s where name = 'kpi') @> '{"org_code":"PSG","net_sales":2320.00,"refunds":380.00,"gross_profit":920.00,"gross_margin_pct":39.66,"prior_net_sales":6000.00,"sales_growth_pct":-61.33,"orders":2}'::jsonb,
                   'period KPIs: net sales 2320 after returns, gross profit 920, margin 39.66%, growth -61.33% against 6000');
select pg_temp.chk((select val #> '{rows,1}' from s where name = 'kpi') @> '{"org_code":"ALL","net_sales":2320.00}'::jsonb,
                   'the portfolio row sums the stores');
select pg_temp.chk(pg_temp.j('pending', $q$select api.kpi_summary_v1('2026-11-01','2026-11-28')::text$q$) ->> 'error' like '%NOT_ACTIVE%',
                   'an inactive account cannot read KPIs');

-- ============ profit bridge ============
select pg_temp.keep('br', pg_temp.j('exec', $q$select api.profit_bridge_v1('2026-11-01','2026-11-28','2026-10-04','2026-10-31', array['PSG'])::text$q$));
select pg_temp.chk((select (val ->> 'opening_gross_profit')::numeric = 2500 and (val ->> 'closing_gross_profit')::numeric = 920
                       and (val ->> 'change')::numeric = -1580 from s where name = 'br'), 'bridge: 2500 to 920, change -1580');
select pg_temp.chk((select jsonb_object_agg(x ->> 'key', (x ->> 'amount')::numeric) from s, jsonb_array_elements(val -> 'steps') x where name = 'br')
                   = '{"volume":-1375,"price_mix":100,"cost":-125,"discounts":-100,"returns":-80}'::jsonb,
                   'bridge steps: volume -1375, price and mix 100, cost -125, discounts -100, returns -80');
select pg_temp.chk((select sum((x ->> 'amount')::numeric) = (val ->> 'change')::numeric and (val ->> 'rounding_adjustment')::numeric = 0
                      from s, jsonb_array_elements(val -> 'steps') x where name = 'br' group by val), 'the steps reconcile exactly to the change');
select pg_temp.chk((select sum((x ->> 'change')::numeric) from s, jsonb_array_elements(val -> 'groups') x where name = 'br') = -1580
               and (select val #>> '{groups,0,group}' from s where name = 'br') = 'Footwear'
               and (select (val #>> '{groups,0,change}')::numeric from s where name = 'br') = -1280,
                   'groups add up to the change; Footwear drove -1280 of it');
select pg_temp.chk((pg_temp.j('exec', $q$select api.profit_bridge_v1('2026-11-01','2026-11-28','2026-10-04','2026-10-31', array['PSG'], 'category', '{"category":["Footwear"]}')::text$q$) ->> 'change')::numeric = -1280,
                   'a filtered bridge (Footwear) explains only Footwear');
select pg_temp.chk((pg_temp.j('exec', $q$select api.profit_bridge_v1('2026-11-01','2026-11-28', null, null, array['PSG'])::text$q$) #>> '{prior,from}') = '2026-10-04',
                   'without a prior period the bridge compares the same number of days just before');
select pg_temp.chk(pg_temp.j('exec', $q$select api.profit_bridge_v1('2026-11-01','2026-11-28', null, null, null, 'city')::text$q$) ->> 'error' like '%BAD_GROUP%'
               and pg_temp.j('exec', $q$select api.profit_bridge_v1('2026-11-01','2026-11-28', null, null, null, 'category', '{"x; drop table y":["1"]}')::text$q$) ->> 'error' like '%UNKNOWN_FILTER_DIMENSION%',
                   'the bridge only groups and filters by allow-listed names');

-- ============ drill-through ============
select pg_temp.keep('dr', pg_temp.j('exec', $q$select api.drill_lines_v1('2026-11-01','2026-11-28', array['PSG'])::text$q$));
select pg_temp.chk((select (val #>> '{totals,lines}')::int = 2 and (val #>> '{totals,net_sales}')::numeric = 2700
                       and (val #>> '{totals,gross_profit}')::numeric = 1000 from s where name = 'dr'),
                   'drill-through totals: 2 lines, net sales 2700 before returns, gross profit 1000');
select pg_temp.chk((select (val #>> '{totals,net_sales}')::numeric from s where name = 'dr') =
                   (select (pg_temp.olap('exec', '{}', '{net_sales}', 'group', '{"organization":["PSG"]}')::jsonb #>> '{rows,0,net_sales}')::numeric
                      - (select coalesce(sum(net_sales_php), 0) from reporting.v_sales_lines where org_key = pg_temp.psg() and full_date between '2026-11-29' and '2026-12-31')),
                   'drill-through totals equal the OLAP cell for the same selection');
select pg_temp.chk((select val::text not like '%CUST-SECRET%' and val #>> '{rows,1,customer}' like 'C-%' from s where name = 'dr'),
                   'customer identifiers are masked');
select pg_temp.chk((pg_temp.j('exec', $q$select api.drill_lines_v1('2026-11-01','2026-11-28', null, '{"category":["Footwear"]}')::text$q$) #>> '{totals,lines}')::int = 1,
                   'a filtered drill returns only the lines of that cell');
select pg_temp.chk((select jsonb_array_length(val -> 'rows') from (select pg_temp.j('exec', $q$select api.drill_lines_v1('2026-10-01','2026-11-28', null, '{}', 'sales', 'date_asc', 2, 3)::text$q$) as val) x) = 1,
                   'pagination: page 2 of 3-row pages holds the fourth line');
select pg_temp.chk((select (val #>> '{totals,refunds}')::numeric = 380 and (val #>> '{totals,cost_reversal}')::numeric = 300
                      from (select pg_temp.j('exec', $q$select api.drill_lines_v1('2026-11-01','2026-11-28', null, '{}', 'returns')::text$q$) as val) x),
                   'drill into returns: refund 380, cost back 300');
select pg_temp.chk(pg_temp.j('exec', $q$select api.drill_lines_v1('2026-11-01','2026-11-28', null, '{"city":["Bacolod City"]}', 'returns')::text$q$) ->> 'error' like '%UNKNOWN_FILTER_DIMENSION%'
               and pg_temp.j('exec', $q$select api.drill_lines_v1('2026-11-01','2026-11-28', null, '{}', 'sales', 'date_desc', 1, 500)::text$q$) ->> 'error' like '%BAD_PAGE%'
               and pg_temp.j('pending', $q$select api.drill_lines_v1('2026-11-01','2026-11-28')::text$q$) ->> 'error' like '%NOT_ACTIVE%',
                   'drill-through rejects unknown filters, oversized pages and inactive accounts');

-- ============ insights ============
update decision.insight_rule set params = params || '{"min_net_sales":1000}' where rule_code = 'margin_drop';
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', 'select decision.evaluate()::text') like 'ERR:42501%'
               and pg_temp.w('select decision.evaluate()::text') not like 'ERR:%', 'only the worker runs the rules directly');
select pg_temp.chk((select string_agg(rule_code || ':' || severity, ',' order by rule_code) from decision.insight)
                   = 'excess_stock:high,margin_drop:medium,sales_drop:high,stock_cover_low:medium,target_pace:high',
                   'rules found: sales -61%, margin -2.01 points, stock running out, slow stock, behind target');
select pg_temp.chk((select (evidence ->> 'change_pct')::numeric from decision.insight where rule_code = 'sales_drop') = -61.3
               and (select investigate ->> 'view' from decision.insight where rule_code = 'sales_drop') = 'bridge',
                   'an insight carries its evidence and where to investigate');
select pg_temp.chk((select summary from decision.insight where rule_code = 'sales_drop') ~ '₱[0-9,]+ against ₱[0-9,]+'
               and (select title from decision.insight where rule_code = 'excess_stock') ~ ': ₱[0-9,]+ tied up'
               and decision.php(-1234.5, 2) = '-₱1,234.50' and decision.php(null) = 'no amount',
                   'insight text shows money with the peso sign');
select pg_temp.chk((select count(*) from app.notification where user_id = pg_temp.uid('exec') and kind = 'insight') = 3
               and (select count(*) from app.notification where user_id = pg_temp.uid('admin') and kind = 'insight') = 3,
                   'Executives and Super Admins are notified of the three high insights');
select pg_temp.keep('ev2', pg_temp.w('select decision.evaluate()::text')::jsonb);
select pg_temp.chk((select val ->> 'new' = '0' and val ->> 'refreshed' = '5' from s where name = 'ev2')
               and (select count(*) from decision.insight) = 5 and (select max(detection_count) from decision.insight) = 2
               and (select count(*) from app.notification where kind = 'insight') = 9,
                   'running the rules again refreshes the same insights without duplicates or new notifications');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', 'select count(*)::text from api.v_insights') = '5'
               and pg_temp.run_as(pg_temp.uid('pending'), 'aal1', 'select count(*)::text from api.v_insights') = '0'
               and pg_temp.run_as(null, '', 'select count(*)::text from api.v_insights', 'anon') like 'ERR:42501%',
                   'active people read insights; inactive and anonymous cannot');

-- acknowledge, dismiss (false positive) and suppression
create function pg_temp.ins(rule text) returns bigint language sql as $$ select insight_id from decision.insight where rule_code = rule order by insight_id desc limit 1 $$;
select pg_temp.keep('ack', to_jsonb(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', format('select api.insight_acknowledge(%s, %L)::text', pg_temp.ins('margin_drop'), 'Looking at it'))));
select pg_temp.chk((select val #>> '{}' from s where name = 'ack') not like 'ERR:%'
               and (select status from decision.insight where insight_id = pg_temp.ins('margin_drop')) = 'acknowledged',
                   'an Executive acknowledges an insight');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', format('select api.insight_acknowledge(%s)::text', pg_temp.ins('margin_drop'))) like 'ERR:PT409%',
                   'acknowledging twice is refused');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', format('select api.insight_dismiss(%s, %L)::text', pg_temp.ins('stock_cover_low'), '')) like 'ERR:PT400%',
                   'dismissing needs a reason');
select pg_temp.run_as(pg_temp.uid('exec'), 'aal1', format('select api.insight_dismiss(%s, %L)::text', pg_temp.ins('stock_cover_low'), 'Restock already ordered'));
select pg_temp.keep('ev3', pg_temp.w('select decision.evaluate()::text')::jsonb);
select pg_temp.chk((select val ->> 'suppressed' = '1' and val ->> 'new' = '0' from s where name = 'ev3')
               and (select count(*) from decision.insight where rule_code = 'stock_cover_low') = 1,
                   'a dismissed condition is suppressed instead of coming back at once');

-- actions
select pg_temp.keep('act', to_jsonb(pg_temp.run_as(pg_temp.uid('exec'), 'aal1',
  format($q$select api.action_create('Review November promotions at ProSportsGear', %L::uuid, '2099-01-31'::date, %s, 'Check footwear markdowns', 'high')::text$q$,
         pg_temp.uid('exec2'), pg_temp.ins('sales_drop')))));
create function pg_temp.act() returns bigint language sql as $$ select (val #>> '{}')::bigint from s where name = 'act' $$;
select pg_temp.chk((select (status, metric_code, (baseline ->> 'value')::numeric, baseline ->> 'from', baseline ->> 'to', priority)
                      = ('open', 'net_sales', 2320::numeric, '2026-11-01', '2026-11-28', 'high') from decision.action where action_id = pg_temp.act()),
                   'an action from an insight records the baseline: net sales 2320 for 1 to 28 Nov');
select pg_temp.chk((select status from decision.insight where insight_id = pg_temp.ins('sales_drop')) = 'in_action'
               and (select count(*) from app.notification where user_id = pg_temp.uid('exec2') and kind = 'action_assigned') = 1,
                   'the insight moves to in action and the owner is notified');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', format($q$select api.action_create('x', %L::uuid, '2099-01-31')::text$q$, pg_temp.uid('exec2'))) like 'ERR:PT400%'
               and pg_temp.run_as(pg_temp.uid('exec'), 'aal1', format($q$select api.action_create('Valid title', %L::uuid, '2000-01-31')::text$q$, pg_temp.uid('exec2'))) like 'ERR:PT400%'
               and pg_temp.run_as(pg_temp.uid('exec'), 'aal1', format($q$select api.action_create('Valid title', %L::uuid, '2099-01-31')::text$q$, pg_temp.uid('pending'))) like 'ERR:PT400%',
                   'an action needs a real title, a future due date and an active owner');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec2'), 'aal1', format('select api.action_update(%s, %L)::text', pg_temp.act(), 'done')) like 'ERR:PT409%',
                   'an action cannot jump to done without closing it');
select pg_temp.keep('upd', to_jsonb(pg_temp.run_as(pg_temp.uid('exec2'), 'aal1', format('select api.action_update(%s, %L, null, null, %L)::text', pg_temp.act(), 'in_progress',
                     'Pull back the footwear markdown from 20% to 10%'))));
select pg_temp.chk((select val #>> '{}' from s where name = 'upd') not like 'ERR:%'
               and (select (status, decision) = ('in_progress', 'Pull back the footwear markdown from 20% to 10%') from decision.action where action_id = pg_temp.act())
               and (select count(*) from app.notification where user_id = pg_temp.uid('exec') and kind = 'action_status') = 1,
                   'the owner starts work and records the decision; the creator hears about it');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec2'), 'aal1', format('select api.action_close(%s, %L)::text', pg_temp.act(), '')) like 'ERR:PT400%',
                   'closing needs an outcome note');
select pg_temp.keep('close', pg_temp.j('exec2', format('select api.action_close(%s, %L)::text', pg_temp.act(), 'Markdown reduced on 2 Dec')));
select pg_temp.chk((select val ->> 'value' = '2320.00' and val ->> 'change' = '0.00' from s where name = 'close')
               and (select status from decision.action where action_id = pg_temp.act()) = 'done'
               and (select status from decision.insight where insight_id = pg_temp.ins('sales_drop')) = 'resolved',
                   'closing measures the outcome against the baseline and resolves the insight');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec2'), 'aal1', format('select api.action_update(%s, %L)::text', pg_temp.act(), 'cancelled')) like 'ERR:PT409%',
                   'a closed action cannot change');
select pg_temp.chk((select string_agg(event_type, ',' order by event_id) from decision.action_event where action_id = pg_temp.act())
                   = 'action_created,action_updated,action_done'
               and (select count(*) from audit.audit_log where action in ('action.created','action.updated','action.closed')) = 3,
                   'every step is in the action timeline and the audit log');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', 'update decision.action_event set note = null returning 1') like 'ERR:42501%'
               and pg_temp.run_as(pg_temp.uid('admin'), 'aal2', format($q$insert into decision.action (title, owner_id, created_by, due_date) values ('x', %L, %L, '2099-01-01') returning 1$q$, pg_temp.uid('admin'), pg_temp.uid('admin'))) like 'ERR:42501%',
                   'nobody edits the timeline or writes actions directly');
select pg_temp.chk((select count(*) from decision.action_event where action_id = pg_temp.act()) = 3, 'the timeline is unchanged');
do $$ begin
  begin update decision.action_event set note = 'x'; raise exception 'not blocked'; exception when others then
    if sqlerrm not like '%append-only%' then raise; end if; end;
end $$;
select pg_temp.chk(true, 'the timeline blocks updates even for the database owner');

-- notifications are private
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec2'), 'aal1', 'select count(*)::text from api.v_my_notifications') = '4'
               and pg_temp.run_as(pg_temp.uid('exec2'), 'aal1', 'select count(*)::text from app.notification') = '4'
               and (select count(*) from app.notification) > 4,
                   'each person reads only their own notifications (the owner: 3 insights and 1 assignment)');
select pg_temp.keep('mr', to_jsonb(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', 'select api.notifications_mark_read()::text')));
select pg_temp.chk((select val #>> '{}' from s where name = 'mr') = '5'
               and (select count(*) from app.notification where user_id = pg_temp.uid('exec2') and read_at is null) = 4,
                   'marking all read touches only my own (3 insights and 2 status updates)');

-- rule settings and conditions that go away
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal2', $q$select api.admin_set_insight_rule('margin_drop', null, '{"drop_pts":5}')::text$q$) like 'ERR:PT403%'
               and pg_temp.run_as(pg_temp.uid('admin'), 'aal2', $q$select api.admin_set_insight_rule('margin_drop', null, '{"nope":5}')::text$q$) like 'ERR:PT400%',
                   'rule changes need a Super Admin and known parameters');
select pg_temp.run_as(pg_temp.uid('admin'), 'aal2', $q$select api.admin_set_insight_rule('margin_drop', null, '{"drop_pts":5}')::text$q$);
select pg_temp.keep('ev4', pg_temp.j('admin', 'select api.admin_evaluate_insights()::text', 'aal2'));
select pg_temp.chk((select status from decision.insight where rule_code = 'margin_drop') = 'cleared'
               and (select val ->> 'cleared' from s where name = 'ev4') = '1',
                   'when a condition is no longer detected the insight clears itself');
select pg_temp.chk((select count(*) from audit.audit_log where action in ('insight.rule_changed','insight.evaluated')) = 2,
                   'rule changes and manual runs are audited');

do $$
declare p int; f int; fl text;
begin
  select count(*) filter (where ok), count(*) filter (where not ok), coalesce(string_agg(msg, ' | ') filter (where not ok), 'none') into p, f, fl from t_results;
  if f > 0 then raise exception 'M40-42 TESTS FAILED: % passed, % failed: %', p, f, fl; end if;
  raise notice 'PASS  M40-42 acceptance checks: % passed, 0 failed', p;
end $$;
rollback;
