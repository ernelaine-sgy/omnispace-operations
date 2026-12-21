-- Migration 57 acceptance tests: the financial calculation layer. One transaction, ALWAYS rolled back.
-- The fixture is the same one scripts/test_finance.mjs uses, so the database and the screens are checked against the
-- same hand-worked numbers. Daily summaries are written directly (the loader and summary rebuild are tested by M4, M5
-- and M40); here only the formulas on top of them are under test.
--
-- Current period 1 to 30 Nov 2026 (previous period: 2 to 31 Oct 2026, the 30 days before).
--   PSG  10 Nov: 4 orders, gross 10,000, discount 1,000, net 9,000, VAT 1,080, shipping 200, costed net 8,000, cogs 5,000, gp 3,000
--   PSG  20 Nov: return of 2 units, refund 900 (VAT refunded 108), cost back to stock 500
--   ZPU  15 Nov: 2 orders, gross 50,000, net 50,000, VAT 6,000, all costed: cogs 40,000, gp 10,000; expenses 3,000
--   KPOP 12 Nov: 3 orders, gross 3,000, discount 300, net 2,700, shipping 150, no cost; KpopHAVEN sends no returns
-- Worked out by hand (current, group):
--   gross 63,000; discounts 1,300; returns 900 (PSG only); net sales = 9,000-900 + 50,000 + 2,700 = 60,800
--   other operating revenue = shipping 200 + 0 + 150 = 350; total revenue 61,150 (VAT 7,080 is not revenue)
--   cogs = 5,000-500 + 40,000 = 44,500; gross profit = 3,000-900+500 + 10,000 = 12,600
--   revenue with a cost = 8,000-900 + 50,000 = 57,100 -> margin 22.07%, cost coverage 93.9% of net sales
--   orders 9; AOV = order-day net 61,700 / 9 = 6,855.56 (refunds of other days do not count)
-- Previous (group): PSG 2 orders net 8,000 costed (gp 4,000) shipping 100; ZPU 1 order net 40,000 (gp 10,000);
--   KPOP 1 order net 1,000 shipping 50 -> net 49,000, revenue 49,150, margin 14,000/48,000 = 29.17%, AOV 12,250
--   net sales growth 24.08%, revenue growth 24.42%
-- Inventory: ZPU snapshots 100,000 (1 Nov) and 60,000 (30 Nov) -> average 80,000, turnover 40,000/80,000 = 0.5 (partial:
--   2 of 30 days); PSG one snapshot 30,000 with 1 of 2 products costed -> 4,500/30,000 = 0.15 (partial); KPOP none.
--   Group: 44,500 / 110,000 = 0.405.
begin;

create temp table t_results (ok boolean, msg text);
create function pg_temp.chk(cond boolean, msg text) returns void language plpgsql as $$
begin insert into t_results values (coalesce(cond, false), msg); end $$;
create function pg_temp.run_as(p_uid uuid, stmt text) returns text language plpgsql as $$
declare v text;
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'aal', 'aal1', 'role', 'authenticated')::text, true);
  begin
    set local role authenticated;
    execute stmt into v;
  exception when others then v := 'ERR:' || sqlstate || ':' || sqlerrm;
  end;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return coalesce(v, '<null>');
end $$;

insert into auth.users (id, email) values ('eeeeeeee-0000-0000-0000-000000000001', 'admin@m57.test'),
                                         ('eeeeeeee-0000-0000-0000-000000000002', 'exec@m57.test');
update app.profiles set is_active = true, role = 'super_admin' where id = 'eeeeeeee-0000-0000-0000-000000000001';
update app.profiles set is_active = true where id = 'eeeeeeee-0000-0000-0000-000000000002';
create function pg_temp.o(c text) returns smallint language sql as $$ select org_key from org.organization where org_code = c $$;
create function pg_temp.d(t text) returns int language sql as $$ select replace(t, '-', '')::int $$;
create function pg_temp.ch() returns smallint language sql as $$ select channel_key from core.dim_channel where channel_type = 'Walk-in' $$;

-- daily sales summaries: (org, day, orders, lines, units, gross, discount, net, tax, shipping, costed_lines, costed net, cogs, gp)
create function pg_temp.day(c text, t text, ord int, gross numeric, disc numeric, tax numeric, ship numeric,
  costed numeric, cogs numeric, gp numeric) returns void language sql as $$
  insert into reporting.daily_org_channel (date_key, org_key, channel_key, orders, lines, units, gross_php, discount_php,
    net_sales_php, tax_php, shipping_php, total_php, costed_lines, net_sales_costed_php, cogs_php, gross_profit_php)
  values (pg_temp.d(t), pg_temp.o(c), pg_temp.ch(), ord, ord, ord, gross, disc, gross - disc, tax, ship, gross - disc + tax + ship,
          case when cogs is null then 0 else ord end, coalesce(costed, 0), cogs, gp) $$;

select pg_temp.day('PSG',  '2026-11-10', 4, 10000, 1000, 1080, 200, 8000, 5000, 3000);
select pg_temp.day('ZPU',  '2026-11-15', 2, 50000, 0, 6000, 0, 50000, 40000, 10000);
select pg_temp.day('KPOP', '2026-11-12', 3, 3000, 300, 0, 150, null, null, null);
select pg_temp.day('PSG',  '2026-10-15', 2, 8000, 0, 960, 100, 8000, 4000, 4000);
select pg_temp.day('ZPU',  '2026-10-20', 1, 40000, 0, 4800, 0, 40000, 30000, 10000);
select pg_temp.day('KPOP', '2026-10-05', 1, 1000, 0, 0, 50, null, null, null);
-- coverage days (outside both periods) so every organization covers both periods in full
select pg_temp.day(c, t, 1, 10, 0, 0, 0, null, null, null)
  from unnest(array['PSG','ZPU','KPOP']) c cross join unnest(array['2026-09-01','2026-12-05']) t;
-- PSG return on 20 Nov
insert into reporting.daily_returns (date_key, org_key, return_lines, units, refund_php, tax_refunded_php)
values (pg_temp.d('2026-11-20'), pg_temp.o('PSG'), 1, 2, 900, 108);
insert into reporting.daily_product_returns (date_key, org_key, product_key, channel_key, return_lines, units, refund_php, costed_units, cost_reversal_php)
values (pg_temp.d('2026-11-20'), pg_temp.o('PSG'), integration._product_key(pg_temp.o('PSG'), 'T57-P1', 'Test product'), pg_temp.ch(), 1, 2, 900, 2, 500);
insert into reporting.daily_expenses (date_key, org_key, expense_category_key, entries, amount_php, tax_php)
values (pg_temp.d('2026-11-15'), pg_temp.o('ZPU'), (select min(expense_category_key) from core.dim_expense_category), 1, 3000, 0);

-- inventory snapshots
insert into integration.sync_batch (org_key, source_system_key, entity, run_type, updated_since, updated_until)
  select o.org_key, s.source_system_key, 'products', 'incremental', '2026-01-01', '2026-12-31'
  from org.organization o join org.source_system s using (org_key) where o.org_code = 'PSG';
create function pg_temp.snap(c text, t text, pid text, qty int, cost numeric) returns void language sql as $$
  insert into core.fact_inventory_snapshot (org_key, date_key, product_key, quantity_on_hand, unit_cost, cost_basis, currency_code,
    fx_rate_to_php, source_updated_at, batch_id)
  values (pg_temp.o(c), pg_temp.d(t), integration._product_key(pg_temp.o(c), pid, pid), qty, cost,
          case when cost is null then 'not_tracked' else 'standard' end, 'PHP', 1, now(), (select min(batch_id::text)::uuid from integration.sync_batch)) $$;
select pg_temp.snap('ZPU', '2026-11-01', 'Z-1', 10, 10000);
select pg_temp.snap('ZPU', '2026-11-30', 'Z-1', 6, 10000);
select pg_temp.snap('PSG', '2026-11-15', 'P-A', 3, 10000);
select pg_temp.snap('PSG', '2026-11-15', 'P-B', 5, null);

-- targets: ZPU net sales 60,000 (Nov); the group's revenue 60,000 and margin 25%; ZPU turnover range 0.4 to 1.0;
-- PSG has only its own system-generated monthly target of 9,000.
create temp table r (name text primary key, v text);
insert into r select 'set_exec', pg_temp.run_as('eeeeeeee-0000-0000-0000-000000000002',
  $q$select api.admin_set_kpi_target('ZPU', 'net_sales', '2026-11-01', 60000)::text$q$);
insert into r select 'set1', pg_temp.run_as('eeeeeeee-0000-0000-0000-000000000001',
  $q$select api.admin_set_kpi_target('ZPU', 'net_sales', '2026-11-01', 60000)::text$q$);
insert into r select 'set2', pg_temp.run_as('eeeeeeee-0000-0000-0000-000000000001',
  $q$select api.admin_set_kpi_target('ALL', 'total_revenue', '2026-11-01', 60000)::text$q$);
insert into r select 'set3', pg_temp.run_as('eeeeeeee-0000-0000-0000-000000000001',
  $q$select api.admin_set_kpi_target('ALL', 'gross_margin_pct', '2026-11-01', 25)::text$q$);
insert into r select 'set4', pg_temp.run_as('eeeeeeee-0000-0000-0000-000000000001',
  $q$select api.admin_set_kpi_threshold('ZPU', 'inventory_turnover', 'range', null, 0.8, 0.4, 1.0)::text$q$);
insert into r select 'bad_month', pg_temp.run_as('eeeeeeee-0000-0000-0000-000000000001',
  $q$select api.admin_set_kpi_target('ZPU', 'net_sales', '2026-11-15', 1)::text$q$);
insert into core.fact_targets (org_key, target_month_key, metric, source_target_id, target_amount, currency_code, fx_rate_to_php, source_updated_at, batch_id)
values (pg_temp.o('PSG'), 20261101, 'net_sales', 'AUTO-202611', 9000, 'PHP', 1, now(), (select min(batch_id::text)::uuid from integration.sync_batch));

select pg_temp.chk((select v from r where name = 'set_exec') like 'ERR:PT403%', 'only a Super Admin sets targets');
select pg_temp.chk((select count(*) from r where name like 'set_' and v like 'ERR%') = 0
               and (select count(*) from r where name in ('set1','set2','set3','set4') and v like 'ERR%') = 0, 'a Super Admin sets targets and thresholds');
select pg_temp.chk((select v from r where name = 'bad_month') like 'ERR:PT400%', 'a target is for a whole month');
select pg_temp.chk((select count(*) from audit.audit_log where action in ('kpi.target_set','kpi.threshold_set')) = 4, 'target and threshold changes are audited');

-- policy seed
select pg_temp.chk((select sends_returns or sends_cost or prices_include_vat is not null from reporting.financial_policy where org_key = pg_temp.o('KPOP')) = false
               and (select sends_expenses from reporting.financial_policy where org_key = pg_temp.o('ZPU'))
               and (select sends_returns and sends_cost and not sends_expenses from reporting.financial_policy where org_key = pg_temp.o('PSG')),
                   'the policy records what each organization sends');

-- daily financials
select pg_temp.chk((select returns_php is null and net_sales_php = 2700 and total_revenue_php = 2850 and cogs_php is null
                      from reporting.v_daily_financials where org_code = 'KPOP' and full_date = '2026-11-12'),
                   'KpopHAVEN: returns unknown (not zero), no cost, revenue = net sales + shipping');
select pg_temp.chk((select sum(gross_sales_php) - sum(discounts_php) - sum(returns_php) + sum(adjustments_php) = sum(net_sales_php)
                      from reporting.v_daily_financials where org_code = 'PSG' and full_date between '2026-11-01' and '2026-11-30'),
                   'PSG reconciles: gross - discounts - returns = net sales');
select pg_temp.chk((select sum(total_revenue_php) = sum(net_sales_php) + sum(other_operating_revenue_php)
                      from reporting.v_daily_financials where full_date between '2026-11-01' and '2026-11-30'),
                   'total revenue = net sales + other operating revenue, never net + revenue');

-- the KPI function
insert into r select 'k', pg_temp.run_as('eeeeeeee-0000-0000-0000-000000000002',
  $q$select api.financial_kpis_v1('2026-11-01', '2026-11-30')::text$q$);
create temp table kr as select x as row from jsonb_array_elements((select v from r where name = 'k')::jsonb -> 'rows') x;
create function pg_temp.kv(org text, kpi text, field text) returns text language sql as $$
  select y ->> field from kr, jsonb_array_elements(kr.row -> 'kpis') y where kr.row ->> 'org_code' = org and y ->> 'kpi_code' = kpi $$;
create function pg_temp.sv(org text, field text) returns text language sql as $$
  select kr.row -> 'secondary' ->> field from kr where kr.row ->> 'org_code' = org $$;

select pg_temp.chk((select count(*) from kr) = 4, 'one row per organization and one for the group');
select pg_temp.chk(pg_temp.kv('ALL', 'total_revenue', 'value')::numeric = 61150, 'group total revenue 61,150');
select pg_temp.chk(pg_temp.kv('ALL', 'net_sales', 'value')::numeric = 60800, 'group net sales 60,800 (after PSG returns)');
select pg_temp.chk(pg_temp.kv('ALL', 'gross_margin_pct', 'value')::numeric = 22.07, 'group margin 22.07% from sums');
select pg_temp.chk(pg_temp.sv('ALL', 'cost_coverage_pct')::numeric = 93.9, 'cost coverage 57,100 / 60,800 = 93.9% of net sales');
select pg_temp.chk(pg_temp.kv('ALL', 'completed_orders', 'value')::numeric = 9, '9 completed orders');
select pg_temp.chk(pg_temp.kv('ALL', 'avg_order_value', 'value')::numeric = 6855.56, 'AOV 6,855.56: order-day net sales / orders');
select pg_temp.chk(pg_temp.kv('ALL', 'net_sales_growth_pct', 'value')::numeric = 24.08, 'net sales growth 24.08%');
select pg_temp.chk(pg_temp.sv('ALL', 'revenue_growth_pct')::numeric = 24.42, 'revenue growth 24.42%');
select pg_temp.chk(pg_temp.kv('ALL', 'gross_margin_pct', 'previous')::numeric = 29.17, 'previous margin 29.17%');
select pg_temp.chk(pg_temp.kv('ALL', 'avg_order_value', 'previous')::numeric = 12250, 'previous AOV 12,250');
select pg_temp.chk(pg_temp.kv('ALL', 'inventory_turnover', 'value')::numeric = 0.405
               and pg_temp.kv('ALL', 'inventory_turnover', 'availability') = 'partial', 'group turnover 0.405, partial');
select pg_temp.chk(pg_temp.kv('ZPU', 'inventory_turnover', 'value')::numeric = 0.5
               and pg_temp.kv('PSG', 'inventory_turnover', 'value')::numeric = 0.15
               and pg_temp.kv('KPOP', 'inventory_turnover', 'value') is null, 'turnover per organization (KpopHAVEN: none)');
select pg_temp.chk(pg_temp.sv('ALL', 'vat_collected')::numeric = 7080 and pg_temp.sv('ALL', 'sales_allowances') is null
               and pg_temp.sv('ALL', 'net_profit') is null, 'VAT listed apart; allowances and net profit unavailable, not zero');
select pg_temp.chk((select row -> 'availability' ->> 'returns' from kr where row ->> 'org_code' = 'KPOP') = 'unavailable'
               and (select row -> 'availability' ->> 'returns' from kr where row ->> 'org_code' = 'ALL') = 'partial'
               and pg_temp.sv('KPOP', 'total_returns') is null, 'missing returns are marked, never zero');
select pg_temp.chk(pg_temp.kv('PSG', 'net_sales', 'value')::numeric = 8100 and pg_temp.kv('PSG', 'gross_margin_pct', 'value')::numeric = 36.62,
                   'PSG: net 8,100; margin 2,600 / 7,100 = 36.62%');
select pg_temp.chk(pg_temp.kv('KPOP', 'gross_margin_pct', 'value') is null and pg_temp.kv('KPOP', 'gross_margin_pct', 'availability') = 'unavailable',
                   'KpopHAVEN margin unavailable');
-- consolidation: organization values add up to the group for additive measures
select pg_temp.chk((select sum((y ->> 'value')::numeric) from kr, jsonb_array_elements(kr.row -> 'kpis') y
                     where kr.row ->> 'org_code' <> 'ALL' and y ->> 'kpi_code' = 'total_revenue') = 61150,
                   'organization revenues add up to the group revenue');
-- targets and status
select pg_temp.chk(pg_temp.kv('ZPU', 'net_sales', 'target')::numeric = 60000 and pg_temp.kv('ZPU', 'net_sales', 'status') = 'failure'
               and pg_temp.kv('ZPU', 'net_sales', 'target_basis') = 'approved', 'ZPU: 50,000 of 60,000 is a failure (below 90%)');
select pg_temp.chk(pg_temp.kv('ALL', 'total_revenue', 'status') = 'success', 'group revenue meets its target');
select pg_temp.chk(pg_temp.kv('ALL', 'gross_margin_pct', 'status') = 'failure', 'group margin 22.07% against 25% (warning from 23%) fails');
select pg_temp.chk(pg_temp.kv('ZPU', 'inventory_turnover', 'status') = 'success', 'ZPU turnover inside its approved range');
select pg_temp.chk(pg_temp.kv('PSG', 'net_sales', 'target')::numeric = 9000 and pg_temp.kv('PSG', 'net_sales', 'target_basis') = 'system_generated'
               and pg_temp.kv('PSG', 'net_sales', 'status') = 'warning', 'PSG: its own generated target is used and marked as such');
select pg_temp.chk(pg_temp.kv('KPOP', 'completed_orders', 'status') = 'no_target', 'no target means no status, not a failure');
select pg_temp.chk(pg_temp.sv('ZPU', 'net_sales_target_attainment_pct')::numeric = 83.3, 'net sales target achievement 83.3%');
-- a partial period prorates additive targets: 1 to 15 Nov is half of ZPU's 60,000
insert into r select 'half', pg_temp.run_as('eeeeeeee-0000-0000-0000-000000000002',
  $q$select api.financial_kpis_v1('2026-11-01', '2026-11-15', array['ZPU'])::text$q$);
select pg_temp.chk((select y ->> 'target' from jsonb_array_elements((select v from r where name = 'half')::jsonb -> 'rows') x,
                     jsonb_array_elements(x -> 'kpis') y where x ->> 'org_code' = 'ZPU' and y ->> 'kpi_code' = 'net_sales')::numeric = 30000,
                   'additive targets are prorated by days');
-- comparability: a store that started inside the previous period is not compared
delete from reporting.daily_org_channel where org_key = pg_temp.o('KPOP') and date_key = pg_temp.d('2026-09-01');
insert into r select 'k2', pg_temp.run_as('eeeeeeee-0000-0000-0000-000000000002',
  $q$select api.financial_kpis_v1('2026-11-01', '2026-11-30')::text$q$);
select pg_temp.chk((select x ->> 'compared_orgs' from jsonb_array_elements((select v from r where name = 'k2')::jsonb -> 'rows') x
                     where x ->> 'org_code' = 'ALL') = '["PSG", "ZPU"]'
               and (select y ->> 'value' from jsonb_array_elements((select v from r where name = 'k2')::jsonb -> 'rows') x,
                     jsonb_array_elements(x -> 'kpis') y where x ->> 'org_code' = 'KPOP' and y ->> 'kpi_code' = 'net_sales_growth_pct') is null,
                   'growth leaves out a store that does not cover both periods');
-- one definition for targets and Action Center baselines
select pg_temp.chk((select actual from reporting.v_target_vs_actual where org_code = 'PSG' and metric = 'net_sales') = 8100,
                   'target actuals are net sales after returns');
select pg_temp.chk(decision.metric_value('avg_order_value', pg_temp.o('PSG'), '2026-11-01', '2026-11-30') = 2250,
                   'Action Center AOV is order-day net sales / orders (9,000 / 4)');
-- access
select pg_temp.chk(pg_temp.run_as(null, $q$select api.financial_kpis_v1('2026-11-01', '2026-11-30')::text$q$) like 'ERR:%',
                   'signed-out callers get nothing');
select pg_temp.chk((select count(*) from reporting.metric_definition where metric_code in ('total_revenue','gross_sales','other_operating_revenue',
                     'sales_allowances','net_profit','revenue_growth_pct')) = 6
               and not (select available from reporting.metric_definition where metric_code = 'net_profit'), 'every metric is in the dictionary');

do $$
declare p int; f int; fl text;
begin
  select count(*) filter (where ok), count(*) filter (where not ok), coalesce(string_agg(msg, ' | ') filter (where not ok), 'none') into p, f, fl from t_results;
  if f > 0 then raise exception 'M57 TESTS FAILED: % passed, % failed: %', p, f, fl; end if;
  raise notice 'PASS  M57 acceptance checks: % passed, 0 failed', p;
end $$;
rollback;
