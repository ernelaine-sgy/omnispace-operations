-- Migration 57: the centralized financial calculation layer (Executive BI and Financial Analytics specification,
-- sections 1 to 5, 8 and 12). Gap analysis: docs/financial-kpi-gap-analysis.md. Definitions: docs/financial-kpis.md.
--
-- 1. reporting.financial_policy: how each organization's data is treated (shipping fees, VAT, and which inputs its
--    integration sends). A measure built on an input an organization does not send is NULL for it, never zero.
-- 2. reporting.v_daily_financials: one row per organization and day with the standard measures, in the order of the
--    reconciliation: gross sales − discounts ± corrections − returns − allowances = net sales; net sales + other
--    operating revenue = total revenue; gross profit and the revenue it was measured on.
-- 3. reporting.kpi_target and reporting.kpi_threshold: targets and success/warning/failure thresholds per organization
--    (or the group) and KPI, set by Super Admins through audited functions. No target is seeded: a target must be
--    approved, not invented. Default thresholds are relative to each organization's own target.
-- 4. reporting.v_inventory_daily: inventory value per organization and snapshot day (for inventory turnover).
-- 5. api.financial_kpis_v1: the seven executive KPIs and the secondary metrics per organization and for the group,
--    with the previous period, change, target, status, availability and data freshness. Ratios from summed amounts.
-- 6. Net sales after returns in v_target_vs_actual, and average order value on the order-day basis in
--    decision.metric_value, so targets and Action Center baselines use the same definitions as the dashboards.
-- 7. Metric dictionary rows for every measure (data only; the KPI Dictionary page stays removed).
-- Nothing here changes or deletes a fact row.

-- ---------------------------------------------------------------- 1. financial policy per organization
create table reporting.financial_policy (
  org_key                smallint primary key references org.organization (org_key) on delete restrict,
  shipping_fee_treatment text not null default 'other_operating_revenue'
                         check (shipping_fee_treatment in ('other_operating_revenue','excluded')),
  prices_include_vat     boolean,                 -- NULL: unknown (the organization sends no tax)
  sends_returns          boolean not null default true,
  sends_cost             boolean not null default true,
  sends_expenses         boolean not null default false,
  sends_allowances       boolean not null default false,
  sends_other_revenue    boolean not null default false,
  sends_inventory_cost   boolean not null default true,
  preorder_recognition   text not null default 'on_completion' check (preorder_recognition in ('on_completion')),
  note                   text,
  updated_by             uuid,
  updated_at             timestamptz not null default now()
);
alter table reporting.financial_policy enable row level security;
grant select on reporting.financial_policy to authenticated;
create policy active_read on reporting.financial_policy for select to authenticated using ((select app.is_active()));
comment on table reporting.financial_policy is
  'How each organization''s figures are treated. Shipping fees charged are other operating revenue (user decision, PR 52) unless set to excluded.';

-- Seed from what each integration sends today (warehouse read, 21 Dec 2026). A new organization gets the defaults.
insert into reporting.financial_policy (org_key, prices_include_vat, sends_returns, sends_cost, sends_expenses, sends_inventory_cost, note)
select o.org_key,
       case o.org_code when 'KPOP' then null else false end,
       o.org_code <> 'KPOP', o.org_code <> 'KPOP', o.org_code = 'ZPU', o.org_code <> 'KPOP',
       case o.org_code
         when 'KPOP' then 'Sends no product cost, no returns (its refunds are payment-level) and no tax.'
         when 'PSG'  then 'Sends cost at sale for most lines, returns and VAT; no operating expenses.'
         when 'ZPU'  then 'Sends standard cost, returns, VAT and operating expenses.'
       end
  from org.organization o
on conflict (org_key) do nothing;

create function api.admin_set_financial_policy(p_org_code text, p_policy jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare v_org smallint; v_old jsonb;
begin
  perform app.admin_gate();
  select org_key into v_org from org.organization where org_code = p_org_code;
  if v_org is null then raise exception 'UNKNOWN_ORGANIZATION' using errcode = 'PT404'; end if;
  if p_policy is null or jsonb_typeof(p_policy) <> 'object'
     or exists (select 1 from jsonb_object_keys(p_policy) k where k not in ('shipping_fee_treatment','prices_include_vat',
        'sends_returns','sends_cost','sends_expenses','sends_allowances','sends_other_revenue','sends_inventory_cost','note')) then
    raise exception 'BAD_POLICY' using errcode = 'PT400';
  end if;
  insert into reporting.financial_policy (org_key) values (v_org) on conflict (org_key) do nothing;
  select to_jsonb(p) - 'updated_at' - 'updated_by' into v_old from reporting.financial_policy p where org_key = v_org;
  update reporting.financial_policy set
    shipping_fee_treatment = coalesce(p_policy ->> 'shipping_fee_treatment', shipping_fee_treatment),
    prices_include_vat = case when p_policy ? 'prices_include_vat' then (p_policy ->> 'prices_include_vat')::boolean else prices_include_vat end,
    sends_returns = coalesce((p_policy ->> 'sends_returns')::boolean, sends_returns),
    sends_cost = coalesce((p_policy ->> 'sends_cost')::boolean, sends_cost),
    sends_expenses = coalesce((p_policy ->> 'sends_expenses')::boolean, sends_expenses),
    sends_allowances = coalesce((p_policy ->> 'sends_allowances')::boolean, sends_allowances),
    sends_other_revenue = coalesce((p_policy ->> 'sends_other_revenue')::boolean, sends_other_revenue),
    sends_inventory_cost = coalesce((p_policy ->> 'sends_inventory_cost')::boolean, sends_inventory_cost),
    note = case when p_policy ? 'note' then p_policy ->> 'note' else note end,
    updated_by = (select auth.uid()), updated_at = now()
  where org_key = v_org;
  perform audit.write_event('kpi.financial_policy_set', 'reporting.financial_policy', p_org_code, v_org, 'success',
    jsonb_build_object('before', v_old, 'change', p_policy));
end $$;
revoke all on function api.admin_set_financial_policy(text, jsonb) from public, anon;
grant execute on function api.admin_set_financial_policy(text, jsonb) to authenticated;

create view api.v_financial_policy with (security_invoker = true) as
  select o.org_code, p.shipping_fee_treatment, p.prices_include_vat, p.sends_returns, p.sends_cost, p.sends_expenses,
         p.sends_allowances, p.sends_other_revenue, p.sends_inventory_cost, p.preorder_recognition, p.note, p.updated_at
    from reporting.financial_policy p join org.organization o on o.org_key = p.org_key;
grant select on api.v_financial_policy to authenticated;

-- ---------------------------------------------------------------- 2. standard daily financial measures
create view reporting.v_daily_financials with (security_invoker = true) as
with j as (
  select k.*,
         coalesce(p.sends_returns, true) as p_returns, coalesce(p.sends_cost, true) as p_cost,
         coalesce(p.sends_expenses, false) as p_expenses,
         coalesce(p.shipping_fee_treatment, 'other_operating_revenue') as p_shipping
    from reporting.v_daily_kpis k left join reporting.financial_policy p on p.org_key = k.org_key)
select date_key, full_date, org_key, org_code,
       gross_php                                                     as gross_sales_php,
       discount_php                                                  as discounts_php,
       round(net_sales_php - (gross_php - discount_php), 2)          as adjustments_php,
       case when p_returns then refund_php end                       as returns_php,
       null::numeric(16,2)                                           as allowances_php,
       case when p_returns then net_sales_after_returns_php else net_sales_php end as net_sales_php,
       net_sales_php                                                 as net_sales_before_returns_php,
       case when p_shipping = 'other_operating_revenue' then shipping_php else 0 end as other_operating_revenue_php,
       shipping_php                                                  as shipping_fees_php,
       case when p_returns then net_sales_after_returns_php else net_sales_php end
         + case when p_shipping = 'other_operating_revenue' then shipping_php else 0 end as total_revenue_php,
       tax_php                                                       as vat_collected_php,
       case when p_cost then cogs_after_returns_php end              as cogs_php,
       case when p_cost then gross_profit_after_returns_php end      as gross_profit_php,
       case when p_cost and gross_profit_after_returns_php is not null then net_sales_costed_after_returns_php else 0 end
                                                                     as costed_revenue_php,
       orders                                                        as completed_orders,
       units,
       case when p_returns then returned_units end                   as returned_units,
       case when p_expenses then expenses_php end                    as operating_expenses_php,
       p_returns as sends_returns, p_cost as sends_cost, p_expenses as sends_expenses
  from j;
grant select on reporting.v_daily_financials to authenticated;
create view api.v_daily_financials with (security_invoker = true) as select * from reporting.v_daily_financials;
grant select on api.v_daily_financials to authenticated;

-- ---------------------------------------------------------------- 3. targets and thresholds
create table reporting.kpi_target (
  scope        text not null check (scope ~ '^[A-Z0-9_]{2,16}$'),   -- an org_code, or ALL for the group
  kpi_code     text not null check (kpi_code in ('total_revenue','net_sales','net_sales_growth_pct','gross_margin_pct',
                                                 'completed_orders','avg_order_value','inventory_turnover')),
  target_month date not null check (extract(day from target_month) = 1),
  target_value numeric(16,4) not null check (target_value > -1000),
  note         text,
  set_by       uuid,
  set_at       timestamptz not null default now(),
  primary key (scope, kpi_code, target_month)
);
alter table reporting.kpi_target enable row level security;
grant select on reporting.kpi_target to authenticated;
create policy active_read on reporting.kpi_target for select to authenticated using ((select app.is_active()));

create table reporting.kpi_threshold (
  scope         text not null check (scope = '*' or scope ~ '^[A-Z0-9_]{2,16}$'),  -- '*' = default for every scope
  kpi_code      text not null check (kpi_code in ('total_revenue','net_sales','net_sales_growth_pct','gross_margin_pct',
                                                  'completed_orders','avg_order_value','inventory_turnover')),
  kind          text not null check (kind in ('attainment','points','range')),
  success_value numeric(10,4),
  warning_value numeric(10,4),
  range_low     numeric(10,4),
  range_high    numeric(10,4),
  updated_by    uuid,
  updated_at    timestamptz not null default now(),
  primary key (scope, kpi_code),
  constraint kpi_threshold_range check (kind <> 'range' or range_low is null or range_high is null or range_low <= range_high)
);
alter table reporting.kpi_threshold enable row level security;
grant select on reporting.kpi_threshold to authenticated;
create policy active_read on reporting.kpi_threshold for select to authenticated using ((select app.is_active()));
-- Defaults are relative to each scope's own target (attainment = share of target, points = percentage points from
-- target), so no organization is held to another's benchmark. Inventory turnover needs an approved range per
-- organization: its default has no range, so its status stays "no target" until one is set.
insert into reporting.kpi_threshold (scope, kpi_code, kind, success_value, warning_value) values
  ('*', 'total_revenue',        'attainment', 1.00, 0.90),
  ('*', 'net_sales',            'attainment', 1.00, 0.90),
  ('*', 'net_sales_growth_pct', 'points',     0,    -5),
  ('*', 'gross_margin_pct',     'points',     0,    -2),
  ('*', 'completed_orders',     'attainment', 1.00, 0.90),
  ('*', 'avg_order_value',      'attainment', 1.00, 0.95),
  ('*', 'inventory_turnover',   'range',      null, 0.80);

create function api.admin_set_kpi_target(p_scope text, p_kpi_code text, p_month date, p_value numeric, p_note text default null)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform app.admin_gate();
  if p_scope is null or (p_scope <> 'ALL' and not exists (select 1 from org.organization where org_code = p_scope)) then
    raise exception 'UNKNOWN_SCOPE' using errcode = 'PT404';
  end if;
  if p_month is null or extract(day from p_month) <> 1 then raise exception 'BAD_MONTH' using errcode = 'PT400'; end if;
  if p_value is null then
    delete from reporting.kpi_target where scope = p_scope and kpi_code = p_kpi_code and target_month = p_month;
  else
    insert into reporting.kpi_target (scope, kpi_code, target_month, target_value, note, set_by)
    values (p_scope, p_kpi_code, p_month, p_value, p_note, (select auth.uid()))
    on conflict (scope, kpi_code, target_month) do update
      set target_value = excluded.target_value, note = excluded.note, set_by = excluded.set_by, set_at = now();
  end if;
  perform audit.write_event('kpi.target_set', 'reporting.kpi_target', p_scope || '/' || p_kpi_code || '/' || p_month,
    (select org_key from org.organization where org_code = p_scope), 'success',
    jsonb_build_object('value', p_value, 'note', p_note));
end $$;
revoke all on function api.admin_set_kpi_target(text, text, date, numeric, text) from public, anon;
grant execute on function api.admin_set_kpi_target(text, text, date, numeric, text) to authenticated;

create function api.admin_set_kpi_threshold(p_scope text, p_kpi_code text, p_kind text, p_success numeric,
  p_warning numeric, p_low numeric default null, p_high numeric default null) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform app.admin_gate();
  if p_scope is null or (p_scope <> '*' and not exists (select 1 from org.organization where org_code = p_scope)) then
    raise exception 'UNKNOWN_SCOPE' using errcode = 'PT404';
  end if;
  insert into reporting.kpi_threshold (scope, kpi_code, kind, success_value, warning_value, range_low, range_high, updated_by)
  values (p_scope, p_kpi_code, p_kind, p_success, p_warning, p_low, p_high, (select auth.uid()))
  on conflict (scope, kpi_code) do update
    set kind = excluded.kind, success_value = excluded.success_value, warning_value = excluded.warning_value,
        range_low = excluded.range_low, range_high = excluded.range_high, updated_by = excluded.updated_by, updated_at = now();
  perform audit.write_event('kpi.threshold_set', 'reporting.kpi_threshold', p_scope || '/' || p_kpi_code,
    (select org_key from org.organization where org_code = p_scope), 'success',
    jsonb_build_object('kind', p_kind, 'success', p_success, 'warning', p_warning, 'low', p_low, 'high', p_high));
end $$;
revoke all on function api.admin_set_kpi_threshold(text, text, text, numeric, numeric, numeric, numeric) from public, anon;
grant execute on function api.admin_set_kpi_threshold(text, text, text, numeric, numeric, numeric, numeric) to authenticated;

create view api.v_kpi_targets with (security_invoker = true) as
  select scope, kpi_code, target_month, target_value, note, set_at from reporting.kpi_target;
create view api.v_kpi_thresholds with (security_invoker = true) as
  select scope, kpi_code, kind, success_value, warning_value, range_low, range_high, updated_at from reporting.kpi_threshold;
grant select on api.v_kpi_targets, api.v_kpi_thresholds to authenticated;

-- Status of one value against its target and threshold (the same rule as kpiStatus in lib/finance.js).
create function reporting.kpi_status(p_value numeric, p_target numeric, p_kind text, p_success numeric, p_warning numeric,
  p_low numeric, p_high numeric) returns text
language sql immutable set search_path = '' as $$
  select case
    when p_value is null then 'unavailable'
    when p_kind = 'range' then
      case when p_low is null or p_high is null then 'no_target'
           when p_value between p_low and p_high then 'success'
           when p_value between p_low * coalesce(p_warning, 0.8) and p_high / nullif(coalesce(p_warning, 0.8), 0) then 'warning'
           else 'failure' end
    when p_target is null then 'no_target'
    when p_kind = 'points' then
      case when p_value >= p_target + coalesce(p_success, 0) then 'success'
           when p_value >= p_target + coalesce(p_warning, 0) then 'warning' else 'failure' end
    when p_target <= 0 then 'no_target'
    when p_value >= p_target * coalesce(p_success, 1) then 'success'
    when p_value >= p_target * coalesce(p_warning, 0.9) then 'warning'
    else 'failure' end $$;
revoke all on function reporting.kpi_status(numeric, numeric, text, numeric, numeric, numeric, numeric) from public, anon;
grant execute on function reporting.kpi_status(numeric, numeric, text, numeric, numeric, numeric, numeric) to authenticated;

-- ---------------------------------------------------------------- 4. inventory value per snapshot day
create view reporting.v_inventory_daily with (security_invoker = true) as
  select i.org_key, o.org_code, i.date_key, d.full_date,
         sum(i.inventory_value_php) as inventory_value_php,     -- NULL when no product of the day has a cost
         count(*)::int as products, count(i.unit_cost)::int as costed_products,
         sum(greatest(i.quantity_on_hand, 0))::bigint as units_on_hand
    from core.fact_inventory_snapshot i
    join org.organization o on o.org_key = i.org_key
    join core.dim_date d on d.date_key = i.date_key
   group by i.org_key, o.org_code, i.date_key, d.full_date;
grant select on reporting.v_inventory_daily to authenticated;
create view api.v_inventory_daily with (security_invoker = true) as select * from reporting.v_inventory_daily;
grant select on api.v_inventory_daily to authenticated;

-- ---------------------------------------------------------------- 5. the executive KPIs for a period
-- One row per visible organization and one for the group (org_code 'ALL'). Growth compares only organizations whose
-- sales cover both whole periods (first sales day on or before the previous period starts, last on or after the
-- period ends); the group's growth uses those organizations only and lists them. Additive targets (revenue, net
-- sales, orders) are prorated by the days of each month inside the period and only given when every month has one;
-- ratio targets are the target of the month the period ends in. Net sales targets fall back to the organization's own
-- monthly targets (core.fact_targets), marked as such: system-generated ones (AUTO-) are a benchmark, not approved.
create function api.financial_kpis_v1(p_from date, p_to date, p_org_codes text[] default null) returns jsonb
language plpgsql stable security invoker set search_path = '' as $$
declare v_days int; v_prev_from date; v_prev_to date; v_rows jsonb; v_end_month date;
begin
  if not coalesce((select app.is_active()), false) then raise exception 'NOT_ACTIVE' using errcode = 'PT403'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 1830 then
    raise exception 'BAD_DATE_RANGE' using errcode = 'PT400';
  end if;
  v_days := p_to - p_from + 1; v_prev_to := p_from - 1; v_prev_from := p_from - v_days;
  v_end_month := date_trunc('month', p_to)::date;

  with f as (
    select * from reporting.v_daily_financials
     where full_date between v_prev_from and p_to and (p_org_codes is null or org_code = any (p_org_codes))
       and (select app.can_see_org(org_key))),
  span as (
    select org_code, min(full_date) filter (where completed_orders > 0) as first_day,
           max(full_date) filter (where completed_orders > 0) as last_day
      from reporting.v_daily_financials
     where (p_org_codes is null or org_code = any (p_org_codes)) and (select app.can_see_org(org_key))
     group by org_code),
  cmp as (select org_code, coalesce(first_day <= v_prev_from and last_day >= p_to, false) as ok, last_day from span),
  per as (   -- per organization and period: 'c' current, 'p' previous
    select org_code, case when full_date >= p_from then 'c' else 'p' end as per,
           sum(gross_sales_php) gross, sum(discounts_php) disc, sum(adjustments_php) adj,
           sum(returns_php) ret, bool_or(sends_returns) sr,
           sum(net_sales_php) net, sum(net_sales_before_returns_php) net_before,
           sum(other_operating_revenue_php) other_rev, sum(shipping_fees_php) ship, sum(total_revenue_php) rev,
           sum(vat_collected_php) vat, sum(cogs_php) cogs, sum(gross_profit_php) gp, sum(costed_revenue_php) costed,
           sum(completed_orders) orders, sum(units) units, sum(returned_units) ret_units,
           sum(operating_expenses_php) opex, bool_or(sends_expenses) se, bool_or(sends_cost) sc
      from f group by org_code, case when full_date >= p_from then 'c' else 'p' end),
  allp as (  -- the group: every organization for current values; only comparable ones for growth
    select 'ALL'::text as org_code, per,
           sum(gross) gross, sum(disc) disc, sum(adj) adj, sum(ret) ret, bool_or(sr) sr, sum(net) net, sum(net_before) net_before,
           sum(other_rev) other_rev, sum(ship) ship, sum(rev) rev, sum(vat) vat, sum(cogs) cogs, sum(gp) gp, sum(costed) costed,
           sum(orders) orders, sum(units) units, sum(ret_units) ret_units, sum(opex) opex, bool_or(se) se, bool_or(sc) sc
      from per group by per),
  allcmp as (
    select per, sum(net) net, sum(rev) rev, sum(gp) gp, sum(costed) costed, sum(orders) orders, sum(net_before) net_before
      from per where org_code in (select org_code from cmp where ok) group by per),
  scopes as (select * from per union all select * from allp),
  inv as (   -- inventory: mean daily value per organization over snapshot days in the period
    select org_code, count(*) snap_days, avg(inventory_value_php) avg_value,
           sum(costed_products)::numeric / nullif(sum(products), 0) cost_share
      from reporting.v_inventory_daily
     where full_date between p_from and p_to and inventory_value_php is not null
       and (p_org_codes is null or org_code = any (p_org_codes)) and (select app.can_see_org(org_key))
     group by org_code),
  turn as (
    select c.org_code, case when i.avg_value > 0 and c.cogs is not null then round(c.cogs / i.avg_value, 3) end as value,
           case when i.org_code is null or not (i.avg_value > 0) or c.cogs is null then 'unavailable'
                when i.snap_days < ceil(v_days / 2.0) or i.cost_share < 0.95 then 'partial' else 'complete' end as status,
           i.avg_value, i.snap_days, i.cost_share, c.cogs
      from per c left join inv i on i.org_code = c.org_code where c.per = 'c'),
  turn_all as (
    select 'ALL'::text as org_code,
           round(sum(cogs) filter (where value is not null) / nullif(sum(avg_value) filter (where value is not null), 0), 3) as value,
           case when count(*) filter (where value is not null) = 0 then 'unavailable'
                when bool_or(status <> 'complete') then 'partial' else 'complete' end as status
      from turn),
  tgt as (   -- targets per scope and KPI for the period
    select s.scope, s.kpi_code,
           case when s.kpi_code in ('total_revenue','net_sales','completed_orders') then
                  case when count(*) filter (where t.target_value is null) = 0
                       then sum(t.target_value * s.days_in / s.month_days) end
                else max(t.target_value) filter (where s.month = v_end_month) end as target
      from (select sc.scope, k.kpi_code, m::date as month,
                   (least(p_to, (m + interval '1 month - 1 day')::date) - greatest(p_from, m::date) + 1) as days_in,
                   extract(day from (m + interval '1 month - 1 day'))::int as month_days
              from (select distinct org_code as scope from scopes) sc
             cross join unnest(array['total_revenue','net_sales','net_sales_growth_pct','gross_margin_pct','completed_orders',
                                     'avg_order_value','inventory_turnover']) k(kpi_code)
             cross join generate_series(date_trunc('month', p_from), date_trunc('month', p_to), interval '1 month') m) s
      left join reporting.kpi_target t on t.scope = s.scope and t.kpi_code = s.kpi_code and t.target_month = s.month
     group by s.scope, s.kpi_code),
  store_tgt as (   -- fallback for net sales: the organization's own monthly targets (prorated the same way)
    select o.org_code as scope,
           case when count(*) filter (where ft.target_amount_php is null) = 0 then sum(ft.target_amount_php * m.days_in / m.month_days) end as target,
           case when bool_or(ft.source_target_id like 'AUTO-%') then 'system_generated' else 'organization' end as basis
      from (select distinct org_code from per) o
     cross join lateral (select g::date as month,
                   (least(p_to, (g + interval '1 month - 1 day')::date) - greatest(p_from, g::date) + 1) as days_in,
                   extract(day from (g + interval '1 month - 1 day'))::int as month_days
              from generate_series(date_trunc('month', p_from), date_trunc('month', p_to), interval '1 month') g) m
      join org.organization oo on oo.org_code = o.org_code
      left join core.fact_targets ft on ft.org_key = oo.org_key and ft.metric = 'net_sales'
                                     and ft.target_month_key = to_char(m.month, 'YYYYMMDD')::int
     group by o.org_code),
  th as (
    select s.scope, k.kpi_code, coalesce(a.kind, d.kind) kind, coalesce(a.success_value, d.success_value) sv,
           coalesce(a.warning_value, d.warning_value) wv, coalesce(a.range_low, d.range_low) lo, coalesce(a.range_high, d.range_high) hi
      from (select distinct org_code as scope from scopes) s
     cross join (select distinct kpi_code from reporting.kpi_threshold) k
      left join reporting.kpi_threshold a on a.scope = s.scope and a.kpi_code = k.kpi_code
      left join reporting.kpi_threshold d on d.scope = '*' and d.kpi_code = k.kpi_code),
  calc as (
    select c.org_code,
           c.gross, c.disc, c.adj, case when c.sr then c.ret end as ret, c.net, c.net_before, c.other_rev, c.ship, c.rev, c.vat,
           c.cogs, c.gp, c.costed, c.orders, c.units, case when c.sr then c.ret_units end as ret_units,
           case when c.se then c.opex end as opex,
           round(100 * c.gp / nullif(c.costed, 0), 2) as gpm,
           round(100 * least(c.costed, c.net) / nullif(c.net, 0), 1) as coverage,   -- costed share of product net sales
           round(c.net_before / nullif(c.orders, 0), 2) as aov,
           -- previous period and growth: per organization only when comparable; the group over comparable ones
           case when c.org_code = 'ALL' then (select net from allcmp where per = 'p')
                when (select ok from cmp where cmp.org_code = c.org_code) then p.net end as prev_net,
           case when c.org_code = 'ALL' then (select net from allcmp where per = 'c') else c.net end as cmp_net,
           case when c.org_code = 'ALL' then (select rev from allcmp where per = 'p')
                when (select ok from cmp where cmp.org_code = c.org_code) then p.rev end as prev_rev,
           case when c.org_code = 'ALL' then (select rev from allcmp where per = 'c') else c.rev end as cmp_rev,
           case when c.org_code = 'ALL' then (select round(100 * gp / nullif(costed, 0), 2) from allcmp where per = 'p')
                when (select ok from cmp where cmp.org_code = c.org_code) then round(100 * p.gp / nullif(p.costed, 0), 2) end as prev_gpm,
           case when c.org_code = 'ALL' then (select orders from allcmp where per = 'p')
                when (select ok from cmp where cmp.org_code = c.org_code) then p.orders end as prev_orders,
           case when c.org_code = 'ALL' then (select orders from allcmp where per = 'c') else c.orders end as cmp_orders,
           case when c.org_code = 'ALL' then (select round(net_before / nullif(orders, 0), 2) from allcmp where per = 'p')
                when (select ok from cmp where cmp.org_code = c.org_code) then round(p.net_before / nullif(p.orders, 0), 2) end as prev_aov,
           case when c.org_code = 'ALL' then (select round(net_before / nullif(orders, 0), 2) from allcmp where per = 'c')
                else round(c.net_before / nullif(c.orders, 0), 2) end as cmp_aov,
           c.sr, c.sc, c.se
      from scopes c left join scopes p on p.org_code = c.org_code and p.per = 'p'
     where c.per = 'c'),
  k as (
    select c.*,
           round(100 * (c.cmp_net - c.prev_net) / nullif(c.prev_net, 0), 2) as net_growth,
           round(100 * (c.cmp_rev - c.prev_rev) / nullif(c.prev_rev, 0), 2) as rev_growth,
           coalesce(case when c.org_code = 'ALL' then (select count(*) = count(*) filter (where sr) from per where per = 'c') else c.sr end, false) as returns_complete,
           coalesce(case when c.org_code = 'ALL' then (select count(*) = count(*) filter (where sc) from per where per = 'c') else c.sc end, false) as cost_complete,
           (select value from turn where turn.org_code = c.org_code union all select value from turn_all where turn_all.org_code = c.org_code) as turnover,
           (select status from turn where turn.org_code = c.org_code union all select status from turn_all where turn_all.org_code = c.org_code) as turnover_status
      from calc c),
  kpi as (
    select k.org_code, x.kpi_code, x.val, x.prev, x.chg, x.avail,
           case when x.kpi_code = 'net_sales' and tg.target is null and k.org_code <> 'ALL' then st.target else tg.target end as target,
           case when tg.target is not null then 'approved'
                when x.kpi_code = 'net_sales' and k.org_code <> 'ALL' and st.target is not null then st.basis end as basis,
           th.kind, th.sv, th.wv, th.lo, th.hi
      from k
     cross join lateral (values
       ('total_revenue', k.rev, k.prev_rev, round((k.cmp_rev - k.prev_rev) / nullif(k.prev_rev, 0), 4),
          case when k.returns_complete then 'complete' else 'partial' end),
       ('net_sales', k.net, k.prev_net, round((k.cmp_net - k.prev_net) / nullif(k.prev_net, 0), 4),
          case when k.returns_complete then 'complete' else 'partial' end),
       ('net_sales_growth_pct', k.net_growth, null, null,
          case when k.net_growth is null then 'unavailable' when k.returns_complete then 'complete' else 'partial' end),
       ('gross_margin_pct', k.gpm, k.prev_gpm, round((k.gpm - k.prev_gpm) / 100, 4),
          case when k.gpm is null then 'unavailable' when k.coverage >= 99.5 then 'complete' else 'partial' end),
       ('completed_orders', k.orders, k.prev_orders, round((k.cmp_orders - k.prev_orders) / nullif(k.prev_orders, 0), 4), 'complete'),
       ('avg_order_value', k.aov, k.prev_aov, round((k.cmp_aov - k.prev_aov) / nullif(k.prev_aov, 0), 4),
          case when k.aov is null then 'unavailable' else 'complete' end),
       ('inventory_turnover', k.turnover, null, null, coalesce(k.turnover_status, 'unavailable'))
     ) x(kpi_code, val, prev, chg, avail)
      left join tgt tg on tg.scope = k.org_code and tg.kpi_code = x.kpi_code
      left join store_tgt st on st.scope = k.org_code
      left join th on th.scope = k.org_code and th.kpi_code = x.kpi_code)
  select coalesce(jsonb_agg(jsonb_build_object(
           'org_code', k.org_code,
           'comparable', case when k.org_code = 'ALL' then null else (select ok from cmp where cmp.org_code = k.org_code) end,
           'compared_orgs', case when k.org_code = 'ALL' then (select coalesce(jsonb_agg(org_code order by org_code), '[]') from cmp where ok) end,
           'last_sales_day', case when k.org_code = 'ALL' then (select max(last_day) from cmp) else (select last_day from cmp where cmp.org_code = k.org_code) end,
           'reconciliation', jsonb_build_object(
             'gross_sales', k.gross, 'discounts', k.disc, 'adjustments', k.adj, 'returns', k.ret, 'allowances', null,
             'net_sales', k.net, 'other_operating_revenue', k.other_rev, 'total_revenue', k.rev),
           'secondary', jsonb_build_object(
             'gross_sales', k.gross, 'gross_profit', k.gp, 'cogs', k.cogs, 'total_discounts', k.disc, 'total_returns', k.ret,
             'sales_allowances', null, 'other_operating_revenue', k.other_rev, 'shipping_fees', k.ship,
             'vat_collected', k.vat, 'operating_expenses', k.opex, 'net_profit', null,
             'revenue_growth_pct', k.rev_growth, 'net_sales_before_returns', k.net_before,
             'cost_coverage_pct', k.coverage, 'units', k.units, 'returned_units', k.ret_units,
             'revenue_target_attainment_pct', (select round(100 * kp.val / nullif(kp.target, 0), 1) from kpi kp
                                                where kp.org_code = k.org_code and kp.kpi_code = 'total_revenue'),
             'net_sales_target_attainment_pct', (select round(100 * kp.val / nullif(kp.target, 0), 1) from kpi kp
                                                 where kp.org_code = k.org_code and kp.kpi_code = 'net_sales')),
           'availability', jsonb_build_object(
             'returns', case when k.returns_complete then 'complete' when k.sr then 'partial' else 'unavailable' end,
             'cost', case when k.cost_complete then 'complete' when k.sc then 'partial' else 'unavailable' end,
             'expenses', case when k.org_code = 'ALL' then
                               case when (select bool_and(se) from per where per = 'c') then 'complete'
                                    when k.se then 'partial' else 'unavailable' end
                              when k.se then 'complete' else 'unavailable' end,
             'allowances', 'unavailable', 'net_profit', 'unavailable'),
           'kpis', (select jsonb_agg(jsonb_build_object(
                      'kpi_code', kp.kpi_code, 'value', kp.val, 'previous', kp.prev, 'change', kp.chg,
                      'availability', kp.avail, 'target', round(kp.target, 2), 'target_basis', kp.basis,
                      'threshold', jsonb_build_object('kind', kp.kind, 'success', kp.sv, 'warning', kp.wv, 'low', kp.lo, 'high', kp.hi),
                      'status', reporting.kpi_status(kp.val, kp.target, kp.kind, kp.sv, kp.wv, kp.lo, kp.hi))
                      order by array_position(array['total_revenue','net_sales','net_sales_growth_pct','gross_margin_pct',
                                                    'completed_orders','avg_order_value','inventory_turnover'], kp.kpi_code))
                      from kpi kp where kp.org_code = k.org_code))
           order by k.org_code = 'ALL', k.org_code), '[]'::jsonb)
    into v_rows from k;

  return jsonb_build_object('version', 1, 'date_from', p_from, 'date_to', p_to, 'prior_from', v_prev_from,
    'prior_to', v_prev_to, 'currency', 'PHP', 'timezone', 'Asia/Manila', 'rows', v_rows,
    'rules', jsonb_build_array(
      'net sales = gross sales - discounts - returns (on the return day) - allowances; corrections are listed',
      'total revenue = net sales + other operating revenue (shipping fees charged, by each organization''s policy); VAT is never revenue',
      'gross profit margin = gross profit / the revenue that has a recorded cost; cost coverage = its share of net sales',
      'average order value = order-day net sales of completed orders / completed orders',
      'ratios come from summed amounts, never averaged across organizations',
      'growth compares only organizations whose data covers both periods',
      'a measure an organization does not send is null, never zero'));
end $$;
revoke all on function api.financial_kpis_v1(date, date, text[]) from public, anon;
grant execute on function api.financial_kpis_v1(date, date, text[]) to authenticated;

-- ---------------------------------------------------------------- 6. one definition for targets and baselines
-- v_target_vs_actual: the same columns as migration 27; actual net sales and gross profit are now after returns,
-- the figures the dashboards show.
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

-- decision.metric_value: unchanged except average order value, now order-day net sales ÷ completed orders.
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
             when 'avg_order_value' then round(sum(net_sales_php) / nullif(sum(orders), 0), 2)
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

-- ---------------------------------------------------------------- 7. metric dictionary
insert into reporting.metric_definition
  (metric_code, metric_name, definition, formula, unit, grain, source, time_basis, refresh, null_rule, additivity, better, owner, available, missing_data) values
('gross_sales', 'Gross sales', 'Recognized product sales before discounts, returns and allowances; VAT and shipping excluded.',
 'sum(quantity * unit_price) for Completed lines', 'PHP', 'sales line', 'reporting.v_daily_financials', 'order date, Asia/Manila',
 'after each warehouse load', 'zero when there are no Completed lines', 'additive', 'higher', 'Finance (to confirm)', true, null),
('other_operating_revenue', 'Other operating revenue', 'Ordinary revenue outside product sales. Today only the shipping fees charged, for organizations whose policy counts them.',
 'sum(shipping_fee) where financial_policy.shipping_fee_treatment = other_operating_revenue', 'PHP', 'organization and day',
 'reporting.v_daily_financials', 'order date', 'after each warehouse load', 'zero when the policy excludes shipping', 'additive', 'higher', 'Finance (to confirm)', true, null),
('total_revenue', 'Total revenue', 'All ordinary revenue: net sales plus other operating revenue. Never net sales added to total revenue; VAT excluded.',
 'net_sales + other_operating_revenue', 'PHP', 'organization and day', 'reporting.v_daily_financials', 'order date; refunds on return date',
 'after each warehouse load', 'zero when there are no sales', 'additive', 'higher', 'Finance (to confirm)', true, null),
('sales_allowances', 'Sales allowances', 'Price reductions granted after sale without a return.', 'sum(allowance_amount)', 'PHP', 'organization and day',
 'needs allowance records', 'allowance date', 'after each warehouse load', 'null: no organization records allowances', 'additive', 'lower',
 'Finance (to confirm)', false, 'No organization sends allowances; they are not in the integration contract'),
('operating_expenses', 'Operating expenses', 'Operating expenses the organization sends.', 'sum(amount)', 'PHP', 'expense entry',
 'core.fact_expenses', 'expense date', 'after each warehouse load', 'null for organizations that send no expenses', 'additive', 'lower',
 'Finance (to confirm)', true, null),
('net_profit', 'Net profit', 'Total income less all costs, expenses and taxes.', 'total_revenue - cogs - operating_expenses - taxes', 'PHP',
 'organization and period', 'needs complete expenses and income tax', 'period', 'after each warehouse load', 'null until complete',
 'additive', 'higher', 'Finance (to confirm)', false, 'Only ZPU sends operating expenses (from 11 Dec 2026); no organization sends income tax'),
('revenue_growth_pct', 'Revenue growth', 'Change in total revenue against the comparable prior period.', '(current - prior) / prior * 100', 'percent',
 'any, computed after summing', 'total_revenue', 'same-length prior period', 'after each warehouse load',
 'null when a store does not cover both periods', 'non_additive', 'higher', 'Finance (to confirm)', true, null),
('revenue_target_attainment_pct', 'Revenue target achievement', 'Total revenue over its approved target.', 'total_revenue / target * 100', 'percent',
 'organization and period', 'reporting.kpi_target', 'calendar month, prorated', 'after each warehouse load', 'null when there is no approved target',
 'non_additive', 'higher', 'Finance (to confirm)', true, null),
('net_sales_target_attainment_pct', 'Net sales target achievement', 'Net sales over its target.', 'net_sales / target * 100', 'percent',
 'organization and period', 'reporting.kpi_target, core.fact_targets', 'calendar month, prorated', 'after each warehouse load',
 'null when there is no target', 'non_additive', 'higher', 'Finance (to confirm)', true, null)
on conflict (metric_code) do nothing;

update reporting.metric_definition set
  definition = 'Net sales of Completed orders on their order day (after discounts, before later returns) per Completed order.',
  formula = 'net_sales_before_returns / orders', version = version + 1, updated_at = now()
 where metric_code = 'avg_order_value';
update reporting.metric_definition set
  definition = 'Gross profit as a share of the revenue that carries a recorded cost. Equals gross profit / total revenue when every product is costed and there is no other operating revenue.',
  formula = 'gross_profit / revenue with a recorded cost * 100', version = version + 1, updated_at = now()
 where metric_code = 'gross_margin_pct';
update reporting.metric_definition set
  definition = 'Period cost of goods sold over the average inventory value of the snapshot days in the period.',
  formula = 'cogs / avg(daily inventory value)', null_rule = 'null when no snapshot in the period has a cost; partial when snapshots cover under half the days',
  version = version + 1, updated_at = now()
 where metric_code = 'inventory_turnover';

select audit.write_event('migration.financial_kpi_layer', 'reporting', null, null, 'success',
  '{"migration":57,"source":"Executive BI and Financial Analytics specification","rules":["total revenue = net sales + other operating revenue","AOV on the order-day basis","measures an organization does not send are null"]}'::jsonb, 'system');
