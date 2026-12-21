-- Rollback of migration 57 (financial calculation layer). Restores every object as migration 56 left it: the new
-- tables, views and functions are dropped, v_target_vs_actual returns to its migration 27 form and
-- decision.metric_value to its migration 42 form, and the metric dictionary rows go back to their migration 40 text.
-- Facts are never touched. Targets, thresholds and policy settings made after migration 57 are lost.
begin;

do $$ begin
  if to_regclass('reporting.financial_policy') is null then
    raise exception 'M57 is not installed here; nothing to roll back.';
  end if;
end $$;

drop function if exists api.financial_kpis_v1(date, date, text[]),
  api.admin_set_financial_policy(text, jsonb),
  api.admin_set_kpi_target(text, text, date, numeric, text),
  api.admin_set_kpi_threshold(text, text, text, numeric, numeric, numeric, numeric),
  reporting.kpi_status(numeric, numeric, text, numeric, numeric, numeric, numeric);
drop view if exists api.v_inventory_daily, reporting.v_inventory_daily, api.v_kpi_targets, api.v_kpi_thresholds,
  api.v_daily_financials, reporting.v_daily_financials, api.v_financial_policy;
drop table if exists reporting.kpi_threshold, reporting.kpi_target, reporting.financial_policy;

create or replace view reporting.v_target_vs_actual with (security_invoker = true) as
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

create or replace function decision.metric_value(p_metric text, p_org smallint, p_from date, p_to date) returns numeric
language plpgsql stable security definer set search_path = '' as $$
declare v numeric;
begin
  if p_metric in ('net_sales','gross_profit','gross_margin_pct','orders','avg_order_value','return_rate_pct','refunds') then
    select case p_metric
             when 'net_sales' then sum(net_sales_after_returns_php)
             when 'gross_profit' then sum(gross_profit_after_returns_php)
             when 'gross_margin_pct' then round(100 * sum(gross_profit_after_returns_php) / nullif(sum(net_sales_costed_after_returns_php), 0), 2)
             when 'orders' then sum(orders)
             when 'avg_order_value' then round(sum(net_sales_after_returns_php) / nullif(sum(orders), 0), 2)
             when 'return_rate_pct' then round(100 * sum(returned_units)::numeric / nullif(sum(units), 0), 2)
             when 'refunds' then sum(refund_php) end
      into v from reporting.v_daily_kpis where org_key = p_org and full_date between p_from and p_to;
  elsif p_metric = 'inventory_value' then
    select sum(inventory_value_php) into v from reporting.v_inventory_current where org_key = p_org;
  elsif p_metric = 'days_of_cover' then
    select round(sum(greatest(quantity_on_hand - coalesce(quantity_reserved, 0), 0))::numeric / nullif(sum(units_sold_30d) / 30.0, 0), 1)
      into v from reporting.v_inventory_current where org_key = p_org;
  elsif p_metric = 'data_freshness_hours' then
    select round(extract(epoch from (now() - max(b.finished_at))) / 3600, 1) into v
      from integration.sync_batch b where b.org_key = p_org and b.status in ('succeeded','partial');
  elsif p_metric = 'target_attainment_pct' then
    select round(100 * sum(actual) / nullif(sum(target_amount_php), 0), 1) into v
      from reporting.v_target_vs_actual where org_key = p_org and metric = 'net_sales'
       and target_month_key between to_char(p_from, 'YYYYMM')::int * 100 + 1 and to_char(p_to, 'YYYYMM')::int * 100 + 1;
  else
    v := null;
  end if;
  return v;
end $$;

delete from reporting.metric_definition where metric_code in ('gross_sales','other_operating_revenue','total_revenue',
  'sales_allowances','operating_expenses','net_profit','revenue_growth_pct','revenue_target_attainment_pct',
  'net_sales_target_attainment_pct');
update reporting.metric_definition set definition = 'Net sales per distinct Completed order.', formula = 'net_sales / orders',
  version = greatest(version - 1, 1), updated_at = now() where metric_code = 'avg_order_value';
update reporting.metric_definition set definition = 'Gross profit as a share of the net sales that carry a cost.',
  formula = 'gross_profit / costed net_sales * 100', version = greatest(version - 1, 1), updated_at = now() where metric_code = 'gross_margin_pct';
update reporting.metric_definition set definition = 'Period cost of goods sold over the average inventory cost of the same period.',
  formula = 'cogs / average(snapshot inventory value)', null_rule = 'null when no snapshot has a cost',
  version = greatest(version - 1, 1), updated_at = now() where metric_code = 'inventory_turnover';

select audit.write_event('migration.rollback_m57_financial_kpi_layer', 'reporting', null, null, 'success', '{"migration":57}'::jsonb, 'system');
commit;
