-- Rollback of migration 64 (screen check fixes). Restores reporting.v_target_vs_actual as migration 57 left it,
-- the three policies as migration 54 created them and integration._payment_method_key as migration 32 left it.
-- Payment methods merged by migration 64 stay merged (a sale line's original spelling was not kept); that changes
-- labels only, never amounts.
begin;

do $$ begin
  if position('kpi_target' in pg_get_viewdef('reporting.v_target_vs_actual'::regclass)) = 0 then
    raise exception 'M64 is not installed here; nothing to roll back.';
  end if;
end $$;

create or replace view reporting.v_target_vs_actual with (security_invoker = true) as
with m as (
  select k.org_key, to_char(k.full_date, 'YYYYMM')::int * 100 + 1 as month_key,
         sum(k.net_sales_after_returns_php) as net_sales_php, sum(k.gross_profit_after_returns_php) as gross_profit_php,
         sum(k.orders) as orders, sum(k.net_sales_costed_after_returns_php) as net_sales_costed_php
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

drop policy v14_receipt_select on core.fact_purchase_receipts;
drop policy v14_movement_select on core.fact_inventory_movements;
drop policy v14_promo_select on core.dim_promotion;
create policy v14_receipt_select on core.fact_purchase_receipts for select to authenticated using (app.can_see_org(org_key));
create policy v14_movement_select on core.fact_inventory_movements for select to authenticated using (app.can_see_org(org_key));
create policy v14_promo_select on core.dim_promotion for select to authenticated using (app.can_see_org(org_key));

create or replace function integration._payment_method_key(p_method text) returns smallint
language plpgsql set search_path = '' as $$
declare k smallint; mn text := coalesce(left(p_method, 80), 'Unknown');
begin
  select payment_method_key into k from core.dim_payment_method where method_name = mn;
  if k is null then
    insert into core.dim_payment_method (payment_type_key, method_name)
    select payment_type_key, mn from core.dim_payment_type where type_name = 'Unknown'
    on conflict (method_name) do nothing;
    select payment_method_key into k from core.dim_payment_method where method_name = mn;
  end if;
  return k;
end $$;

select audit.write_event('migration.rollback_m64_screen_check_fixes', 'migration', '20261222000064', null, 'success', '{}'::jsonb);

commit;
