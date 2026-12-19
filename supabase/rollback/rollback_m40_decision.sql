-- Rollback of migrations 40 to 42 (semantic layer, diagnostics, decision support). Restores every object exactly as
-- migration 33 left it: the decision schema and notifications are dropped, the daily KPI view and the reporting
-- rebuild return to their migration 26/27 form, and the category map is emptied again (products go back under each
-- store's Unmapped category; the category rows created meanwhile stay, unused, as dimension members).
-- Facts are never touched. The insight and action history is lost, so take a copy of decision.* first if it matters.
begin;

do $$ begin
  if to_regclass('reporting.metric_definition') is null then
    raise exception 'M40-42 is not installed here; nothing to roll back.';
  end if;
end $$;

-- 42: decision support
drop function if exists api.insight_acknowledge(bigint, text), api.insight_dismiss(bigint, text),
  api.action_create(text, uuid, date, bigint, text, text, text, text), api.action_update(bigint, text, uuid, date, text, text),
  api.action_close(bigint, text), api.notifications_mark_read(bigint[]), api.admin_evaluate_insights(),
  api.admin_set_insight_rule(text, boolean, jsonb);
drop view if exists api.v_insights, api.v_actions, api.v_action_events, api.v_insight_rules, api.v_my_notifications, api.v_assignable_people;
drop table if exists app.notification;
drop schema if exists decision cascade;

-- 41: diagnostics
drop function if exists api.profit_bridge_v1(date, date, date, date, text[], text, jsonb),
  api.drill_lines_v1(date, date, text[], jsonb, text, text, int, int),
  reporting.filter_sql(jsonb, text, text[]), reporting.drill_dimensions(), reporting.return_dimensions();
drop view if exists reporting.v_return_lines, reporting.v_sales_lines;

-- 40: category map back to empty, products back under Unmapped
delete from core.category_map;
do $$ declare o record; begin
  for o in select org_key from org.organization loop perform core.apply_category_map(o.org_key); end loop;
end $$;
drop view if exists api.v_category_map;
drop function if exists api.admin_map_category(text, text, text), core.apply_category_map(smallint), core.org_department(smallint),
  api.kpi_summary_v1(date, date, text[]);
drop view if exists api.v_metric_definitions;
drop table if exists reporting.metric_definition;

-- daily KPI view and its dependants, exactly as migrations 27 and 28 created them
drop view api.v_target_vs_actual, reporting.v_target_vs_actual, api.v_daily_kpis, reporting.v_daily_kpis;
create view reporting.v_daily_kpis with (security_invoker = true) as
with s as (
  select date_key, org_key, sum(orders) as orders, sum(lines) as lines, sum(units) as units, sum(gross_php) as gross_php,
         sum(discount_php) as discount_php, sum(net_sales_php) as net_sales_php, sum(tax_php) as tax_php,
         sum(shipping_php) as shipping_php, sum(total_php) as total_php, sum(costed_lines) as costed_lines,
         sum(net_sales_costed_php) as net_sales_costed_php, sum(cogs_php) as cogs_php, sum(gross_profit_php) as gross_profit_php
    from reporting.daily_org_channel group by date_key, org_key),
a as (
  select date_key, org_key,
         coalesce(sum(amount_php) filter (where measure = 'net_sales'), 0) as adj_net_sales,
         coalesce(sum(amount_php) filter (where measure = 'discount'),  0) as adj_discount,
         coalesce(sum(amount_php) filter (where measure = 'tax'),       0) as adj_tax,
         coalesce(sum(amount_php) filter (where measure = 'shipping'),  0) as adj_shipping,
         sum(amount_php) filter (where measure = 'cogs')                   as adj_cogs,
         coalesce(sum(amount_php) filter (where measure = 'expense'),   0) as adj_expense,
         coalesce(sum(amount_php) filter (where measure = 'refund'),    0) as adj_refund,
         count(*) as adjustment_entries
    from reporting.daily_adjustments group by date_key, org_key),
r as (select date_key, org_key, units as returned_units, refund_php, tax_refunded_php from reporting.daily_returns),
e as (select date_key, org_key, sum(amount_php) as expenses_php, sum(tax_php) as expense_tax_php
        from reporting.daily_expenses group by date_key, org_key),
k as (select date_key, org_key from s union select date_key, org_key from a
      union select date_key, org_key from r union select date_key, org_key from e)
select k.date_key, d.full_date, k.org_key, o.org_code,
       coalesce(s.orders, 0)::int  as orders,
       coalesce(s.lines, 0)::int   as lines,
       coalesce(s.units, 0)::int   as units,
       coalesce(s.gross_php, 0)    as gross_php,
       coalesce(s.discount_php, 0) + coalesce(a.adj_discount, 0) as discount_php,
       coalesce(s.net_sales_php, 0) + coalesce(a.adj_net_sales, 0) as net_sales_php,
       coalesce(s.tax_php, 0) + coalesce(a.adj_tax, 0) as tax_php,
       coalesce(s.shipping_php, 0) + coalesce(a.adj_shipping, 0) as shipping_php,
       coalesce(s.total_php, 0) + coalesce(a.adj_net_sales, 0) + coalesce(a.adj_tax, 0) + coalesce(a.adj_shipping, 0) as total_php,
       coalesce(s.costed_lines, 0)::int as costed_lines,
       coalesce(s.net_sales_costed_php, 0) as net_sales_costed_php,
       case when coalesce(s.net_sales_php, 0) > 0
            then round(100 * coalesce(s.net_sales_costed_php, 0) / s.net_sales_php, 1) end as cost_coverage_pct,
       case when s.cogs_php is not null or a.adj_cogs is not null
            then coalesce(s.cogs_php, 0) + coalesce(a.adj_cogs, 0) end as cogs_php,
       case when s.gross_profit_php is not null or a.adj_cogs is not null
            then coalesce(s.gross_profit_php, 0) - coalesce(a.adj_cogs, 0) end as gross_profit_php,
       case when coalesce(s.net_sales_costed_php, 0) > 0 and (s.gross_profit_php is not null or a.adj_cogs is not null)
            then round(100 * (coalesce(s.gross_profit_php, 0) - coalesce(a.adj_cogs, 0)) / s.net_sales_costed_php, 2) end as gross_margin_pct,
       coalesce(r.returned_units, 0)::int as returned_units,
       coalesce(r.refund_php, 0) + coalesce(a.adj_refund, 0) as refund_php,
       coalesce(r.tax_refunded_php, 0) as tax_refunded_php,
       coalesce(e.expenses_php, 0) + coalesce(a.adj_expense, 0) as expenses_php,
       case when s.gross_profit_php is not null or a.adj_cogs is not null
            then coalesce(s.gross_profit_php, 0) - coalesce(a.adj_cogs, 0) - (coalesce(e.expenses_php, 0) + coalesce(a.adj_expense, 0)) end
         as operating_profit_php,
       coalesce(a.adjustment_entries, 0)::int as adjustment_entries
  from k
  join core.dim_date d on d.date_key = k.date_key
  join org.organization o on o.org_key = k.org_key
  left join s on s.date_key = k.date_key and s.org_key = k.org_key
  left join a on a.date_key = k.date_key and a.org_key = k.org_key
  left join r on r.date_key = k.date_key and r.org_key = k.org_key
  left join e on e.date_key = k.date_key and e.org_key = k.org_key;


create view reporting.v_target_vs_actual with (security_invoker = true) as
with m as (
  select k.org_key, to_char(k.full_date, 'YYYYMM')::int * 100 + 1 as month_key,
         sum(k.net_sales_php) as net_sales_php, sum(k.gross_profit_php) as gross_profit_php, sum(k.orders) as orders,
         sum(k.net_sales_costed_php) as net_sales_costed_php
    from reporting.v_daily_kpis k group by k.org_key, to_char(k.full_date, 'YYYYMM'))
select t.org_key, o.org_code, t.target_month_key, d.year_month, t.metric, t.target_amount_php,
       case t.metric when 'net_sales' then m.net_sales_php when 'gross_profit' then m.gross_profit_php
                     when 'orders' then m.orders end as actual,
       case when t.target_amount_php > 0 then
         round(100 * (case t.metric when 'net_sales' then m.net_sales_php when 'gross_profit' then m.gross_profit_php
                                    when 'orders' then m.orders end) / t.target_amount_php, 1) end as attainment_pct,
       case when t.metric = 'gross_profit' and coalesce(m.net_sales_php, 0) > 0
            then round(100 * coalesce(m.net_sales_costed_php, 0) / m.net_sales_php, 1) end as cost_coverage_pct
  from core.fact_targets t
  join org.organization o on o.org_key = t.org_key
  join core.dim_date d on d.date_key = t.target_month_key
  left join m on m.org_key = t.org_key and m.month_key = t.target_month_key;


create view api.v_daily_kpis with (security_invoker = true) as select * from reporting.v_daily_kpis;
create view api.v_target_vs_actual with (security_invoker = true) as select * from reporting.v_target_vs_actual;
grant select on reporting.v_daily_kpis, reporting.v_target_vs_actual to authenticated;
grant select on api.v_daily_kpis, api.v_target_vs_actual to authenticated;

create or replace function reporting.rebuild(p_org smallint, p_fact text, p_dates int[]) returns int
language plpgsql security definer set search_path = '' as $$
declare n int := 0; m int;
begin
  if p_fact = 'sales' then
    delete from reporting.daily_org_channel   where org_key = p_org and date_key = any (p_dates);
    delete from reporting.daily_product_sales where org_key = p_org and date_key = any (p_dates);
    insert into reporting.daily_org_channel (date_key, org_key, channel_key, orders, lines, units, gross_php, discount_php,
      net_sales_php, tax_php, shipping_php, total_php, costed_lines, net_sales_costed_php, cogs_php, gross_profit_php)
    select f.date_key, f.org_key, f.channel_key, count(distinct f.source_order_id), count(*), sum(f.quantity),
           sum(f.gross_php), sum(f.discount_php), sum(f.net_sales_php), sum(f.tax_php), sum(f.shipping_php), sum(f.total_php),
           count(f.unit_cost), coalesce(sum(f.net_sales_php) filter (where f.unit_cost is not null), 0),
           sum(f.cogs_php), sum(f.gross_profit_php)
      from core.fact_sales_line f join core.dim_order_status s using (status_key)
     where f.org_key = p_org and f.date_key = any (p_dates) and s.status_name = 'Completed'
     group by f.date_key, f.org_key, f.channel_key;
    get diagnostics m = row_count; n := n + m;
    insert into reporting.daily_product_sales (date_key, org_key, product_key, channel_key, orders, units, discount_php,
      net_sales_php, tax_php, costed_lines, net_sales_costed_php, cogs_php, gross_profit_php)
    select f.date_key, f.org_key, f.product_key, f.channel_key, count(distinct f.source_order_id), sum(f.quantity),
           sum(f.discount_php), sum(f.net_sales_php), sum(f.tax_php),
           count(f.unit_cost), coalesce(sum(f.net_sales_php) filter (where f.unit_cost is not null), 0),
           sum(f.cogs_php), sum(f.gross_profit_php)
      from core.fact_sales_line f join core.dim_order_status s using (status_key)
     where f.org_key = p_org and f.date_key = any (p_dates) and s.status_name = 'Completed'
     group by f.date_key, f.org_key, f.product_key, f.channel_key;
    get diagnostics m = row_count; n := n + m;
  elsif p_fact = 'returns' then
    delete from reporting.daily_returns where org_key = p_org and date_key = any (p_dates);
    insert into reporting.daily_returns (date_key, org_key, return_lines, units, refund_php, tax_refunded_php)
    select date_key, org_key, count(*), sum(return_quantity), sum(refund_php), sum(tax_refunded_php)
      from core.fact_returns where org_key = p_org and date_key = any (p_dates) group by date_key, org_key;
    get diagnostics n = row_count;
  elsif p_fact = 'expenses' then
    delete from reporting.daily_expenses where org_key = p_org and date_key = any (p_dates);
    insert into reporting.daily_expenses (date_key, org_key, expense_category_key, entries, amount_php, tax_php)
    select date_key, org_key, expense_category_key, count(*), sum(amount_php), sum(tax_php)
      from core.fact_expenses where org_key = p_org and date_key = any (p_dates)
     group by date_key, org_key, expense_category_key;
    get diagnostics n = row_count;
  end if;
  -- 'inventory' and 'targets' have no summary table (20.7 reads them through views)
  return n;
end $$;


revoke all on function reporting.rebuild(smallint, text, int[]) from public, anon, authenticated;
drop table if exists reporting.daily_product_returns;
drop function if exists app.can_see_org(smallint);

select audit.write_event('migration.rollback_m40_decision', 'reporting', null, null, 'success',
  '{"rolled_back":[40,41,42]}'::jsonb, 'system');
commit;
