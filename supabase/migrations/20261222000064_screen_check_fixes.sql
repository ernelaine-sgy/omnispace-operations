-- Migration 64: three fixes from the 22 Dec 2026 check of every screen.
--
-- 1. Monthly targets. The Organizations and BI Analytics "Monthly targets" sections and the Executive month-to-date
--    pace read reporting.v_target_vs_actual, which only knew the targets an organization sends (core.fact_targets;
--    no store sends any). Targets a Super Admin approves in OmniSpace live in reporting.kpi_target, so those screens
--    said "No monthly targets are set" while the KPI cards showed them. The view now also returns each
--    organization's approved monthly net sales target from reporting.kpi_target, for any month the organization did
--    not send one itself. Columns are unchanged.
-- 2. Stock movement chart. core.fact_inventory_movements, core.fact_purchase_receipts and core.dim_promotion used
--    app.can_see_org(org_key) as their policy, which runs once per row: a 30-day query on the stores' daily
--    movements took about 20 seconds and the screen gave up. The policies now use the same inline form as the sales
--    facts (role checks evaluated once per query). Who can see what is unchanged.
-- 3. Payment method names. The stores spell the same method differently ("Bank transfer", "Bank Transfer"), so the
--    payment charts showed one method twice. Payment methods are now matched without regard to letter case and
--    spaces at the ends; existing sale lines move to one entry per method (the spelling with the most sale lines),
--    and the unused spellings are removed.
begin;

-- ---------------------------------------------------------------- 1. targets
create or replace view reporting.v_target_vs_actual with (security_invoker = true) as
with m as (
  select k.org_key, to_char(k.full_date, 'YYYYMM')::int * 100 + 1 as month_key,
         sum(k.net_sales_after_returns_php) as net_sales_php, sum(k.gross_profit_after_returns_php) as gross_profit_php,
         sum(k.orders) as orders, sum(k.net_sales_costed_after_returns_php) as net_sales_costed_php
    from reporting.v_daily_kpis k group by k.org_key, to_char(k.full_date, 'YYYYMM')),
t as (
  select ft.org_key, ft.target_month_key, ft.metric, ft.target_amount_php
    from core.fact_targets ft
  union all
  select o.org_key, to_char(kt.target_month, 'YYYYMMDD')::int, 'net_sales', round(kt.target_value, 2)::numeric(16,2)
    from reporting.kpi_target kt
    join org.organization o on o.org_code = kt.scope
   where kt.kpi_code = 'net_sales'
     and not exists (select 1 from core.fact_targets ft
                      where ft.org_key = o.org_key and ft.metric = 'net_sales'
                        and ft.target_month_key = to_char(kt.target_month, 'YYYYMMDD')::int))
select t.org_key, o.org_code, t.target_month_key, d.year_month, t.metric, t.target_amount_php,
       case t.metric when 'net_sales' then m.net_sales_php when 'gross_profit' then m.gross_profit_php
                     when 'orders' then m.orders end as actual,
       case when t.target_amount_php > 0 then
         round(100 * (case t.metric when 'net_sales' then m.net_sales_php when 'gross_profit' then m.gross_profit_php
                                    when 'orders' then m.orders end) / t.target_amount_php, 1) end as attainment_pct,
       case when t.metric = 'gross_profit' and coalesce(m.net_sales_php, 0) > 0
            then round(100 * coalesce(m.net_sales_costed_php, 0) / m.net_sales_php, 1) end as cost_coverage_pct
  from t
  join org.organization o on o.org_key = t.org_key
  join core.dim_date d on d.date_key = t.target_month_key
  left join m on m.org_key = t.org_key and m.month_key = t.target_month_key;

-- ---------------------------------------------------------------- 2. policies evaluated once per query
drop policy v14_receipt_select on core.fact_purchase_receipts;
drop policy v14_movement_select on core.fact_inventory_movements;
drop policy v14_promo_select on core.dim_promotion;
create policy v14_receipt_select on core.fact_purchase_receipts for select to authenticated
  using ((select app.has_role('super_admin')) or (select app.has_role('executive')) or org_key = (select app.user_org_key()));
create policy v14_movement_select on core.fact_inventory_movements for select to authenticated
  using ((select app.has_role('super_admin')) or (select app.has_role('executive')) or org_key = (select app.user_org_key()));
create policy v14_promo_select on core.dim_promotion for select to authenticated
  using ((select app.has_role('super_admin')) or (select app.has_role('executive')) or org_key = (select app.user_org_key()));

-- ---------------------------------------------------------------- 3. one entry per payment method
create or replace function integration._payment_method_key(p_method text) returns smallint
language plpgsql set search_path = '' as $$
declare k smallint; mn text := coalesce(nullif(btrim(left(p_method, 80)), ''), 'Unknown');
begin
  select payment_method_key into k from core.dim_payment_method
   where lower(btrim(method_name)) = lower(mn) order by payment_method_key limit 1;
  if k is null then
    insert into core.dim_payment_method (payment_type_key, method_name)
    select payment_type_key, mn from core.dim_payment_type where type_name = 'Unknown'
    on conflict (method_name) do nothing;
    select payment_method_key into k from core.dim_payment_method
     where lower(btrim(method_name)) = lower(mn) order by payment_method_key limit 1;
  end if;
  return k;
end $$;

create temp table m64_payment_map on commit drop as
with g as (
  select d.payment_method_key as k, lower(btrim(d.method_name)) as l,
         (select count(*) from core.fact_sales_line f where f.payment_method_key = d.payment_method_key) as n
    from core.dim_payment_method d),
c as (select distinct on (l) l, k from g order by l, n desc, k)
select g.k as from_key, c.k as to_key from g join c using (l) where g.k <> c.k;

update core.fact_sales_line f set payment_method_key = m.to_key
  from m64_payment_map m where f.payment_method_key = m.from_key;
delete from core.dim_payment_method d using m64_payment_map m where d.payment_method_key = m.from_key;

select audit.write_event('migration.screen_check_fixes', 'migration', '20261222000064', null, 'success',
  jsonb_build_object('targets_from_kpi_target', true, 'policies_inlined', 3,
                     'payment_methods_merged', (select count(*) from m64_payment_map)));

commit;
