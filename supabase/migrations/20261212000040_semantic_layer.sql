-- Migration 40: the governed semantic layer (Enterprise BI specification sections 07 and 11).
--
-- 1. reporting.metric_definition: the KPI dictionary as data. Every measure the screens show has an owner, grain,
--    source, currency, time basis, refresh, null rule and additivity. Measures the stores cannot feed yet are listed
--    with available = false and the fields they need, so no screen shows an invented number for them.
-- 2. Recognized net sales after returns. Refunds reduce net sales on the RETURN date (proposed rule, Finance to
--    confirm). The cost of returned units goes back (cost reversal) unless the store says the item was not restocked.
--    reporting.daily_product_returns holds returns per product and channel, so profit can be explained by category.
-- 3. The category hierarchy. Every store already sends its own category label, but core.category_map was empty, so
--    every product sat under "Unmapped". The map is seeded one to one with each store's own labels under the store's
--    department, products are re-pointed, and Super Admins can change the map (api.admin_map_category, MFA, audited).
-- 4. app.can_see_org(org_key): the single organization-scope rule every new policy uses. Today every active user
--    sees every organization (unchanged behaviour); store accounts (roadmap phase 2) change only this function.
-- 5. api.kpi_summary_v1: period KPIs per store and for the portfolio, computed from summed amounts (never by
--    averaging percentages), with data freshness and coverage beside them.
-- Nothing here changes or deletes a fact row. Reporting tables are rebuilt from facts, which is repeatable.

-- ---------------------------------------------------------------- 4. organization scope helper
create function app.can_see_org(p_org_key smallint) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select app.is_active()), false) and p_org_key is not null $$;
revoke all on function app.can_see_org(smallint) from public, anon;
grant execute on function app.can_see_org(smallint) to authenticated;
comment on function app.can_see_org(smallint) is
  'The one organization-scope rule. Phase 1: every active user sees every organization. Store accounts change only this.';

-- ---------------------------------------------------------------- 1. KPI dictionary
create table reporting.metric_definition (
  metric_code  text primary key check (metric_code ~ '^[a-z][a-z0-9_]{1,40}$'),
  metric_name  text not null check (length(btrim(metric_name)) between 1 and 80),
  definition   text not null,
  formula      text not null,
  unit         text not null check (unit in ('PHP','percent','count','days','ratio','hours')),
  grain        text not null,
  source       text not null,
  time_basis   text not null,
  refresh      text not null,
  null_rule    text not null,
  additivity   text not null check (additivity in ('additive','semi_additive','non_additive')),
  better       text not null check (better in ('higher','lower','neutral')),
  owner        text not null,
  status       text not null default 'proposed' check (status in ('proposed','approved','retired')),
  available    boolean not null default true,
  missing_data text,
  version      int not null default 1 check (version >= 1),
  updated_at   timestamptz not null default now(),
  constraint metric_definition_missing check (available or missing_data is not null)
);
alter table reporting.metric_definition enable row level security;
grant select on reporting.metric_definition to authenticated;
create policy active_read on reporting.metric_definition for select to authenticated using ((select app.is_active()));

insert into reporting.metric_definition
  (metric_code, metric_name, definition, formula, unit, grain, source, time_basis, refresh, null_rule, additivity, better, owner, available, missing_data) values
('net_sales_before_returns', 'Net sales before returns', 'Completed sales less line discounts, excluding collected sales tax and shipping.',
 'sum(quantity * unit_price - discount_amount) for Completed lines', 'PHP', 'sales line', 'core.fact_sales_line', 'order date, Asia/Manila',
 'after each warehouse load', 'zero when there are no Completed lines', 'additive', 'higher', 'Finance (to confirm)', true, null),
('refunds', 'Refunds', 'Refunded amount of returned lines, excluding refunded tax.', 'sum(refund_amount)', 'PHP', 'return line',
 'core.fact_returns', 'return date, Asia/Manila', 'after each warehouse load', 'zero when there are no returns', 'additive', 'lower', 'Finance (to confirm)', true, null),
('net_sales', 'Net sales', 'Recognized sales: gross sales less discounts and returns, excluding collected sales tax (spec 07).',
 'net_sales_before_returns - refunds (refunds on the return date)', 'PHP', 'organization and day', 'reporting.v_daily_kpis',
 'order date for sales, return date for refunds', 'after each warehouse load', 'zero when there are no sales or returns', 'additive', 'higher',
 'Finance (to confirm)', true, null),
('cogs', 'Cost of goods sold', 'Recorded unit cost times units sold, less the cost of returned units that went back to stock.',
 'sum(quantity * unit_cost) - cost_reversal', 'PHP', 'sales line', 'core.fact_sales_line, core.fact_returns', 'order date; reversal on return date',
 'after each warehouse load', 'null when no line in the group has a recorded cost; never treated as zero', 'additive', 'lower', 'Finance (to confirm)', true, null),
('cost_reversal', 'Cost of returned units', 'Original unit cost of returned units, unless the store marks the item as not restocked.',
 'sum(return_quantity * original line unit cost) where restocked is not false', 'PHP', 'return line', 'core.fact_returns joined to core.fact_sales_line',
 'return date', 'after each warehouse load', 'null when the original line has no cost', 'additive', 'neutral', 'Finance (to confirm)', true, null),
('gross_profit', 'Gross profit', 'Net sales minus recognized cost of goods sold (spec 07).', 'net_sales - cogs (costed lines only)', 'PHP',
 'organization and day', 'reporting.v_daily_kpis', 'as net sales', 'after each warehouse load', 'null when no cost is recorded', 'additive', 'higher',
 'Finance (to confirm)', true, null),
('gross_margin_pct', 'Gross margin', 'Gross profit as a share of the net sales that carry a cost.', 'gross_profit / costed net_sales * 100',
 'percent', 'any, computed after summing', 'gross_profit, net_sales', 'as net sales', 'after each warehouse load',
 'null when the denominator is zero; never averaged across stores', 'non_additive', 'higher', 'Finance (to confirm)', true, null),
('sales_growth_pct', 'Sales growth', 'Change in net sales against the comparable prior period.', '(current - prior) / prior * 100', 'percent',
 'any, computed after summing', 'net_sales', 'same-length prior period', 'after each warehouse load',
 'null and flagged when the prior period is zero or a store does not cover both periods', 'non_additive', 'higher', 'Finance (to confirm)', true, null),
('orders', 'Completed orders', 'Distinct Completed orders.', 'count(distinct source_order_id)', 'count', 'order', 'core.fact_sales_line',
 'order date', 'after each warehouse load', 'zero when there are no orders', 'additive', 'higher', 'Operations (to confirm)', true, null),
('avg_order_value', 'Average order value', 'Net sales per distinct Completed order.', 'net_sales / orders', 'PHP', 'any, computed after summing',
 'net_sales, orders', 'order date', 'after each warehouse load', 'null when there are no orders', 'non_additive', 'higher', 'Finance (to confirm)', true, null),
('return_rate_pct', 'Return rate', 'Returned units as a share of units sold in the same period.', 'returned units / units sold * 100',
 'percent', 'any, computed after summing', 'core.fact_returns, core.fact_sales_line', 'return date against sale date (period cohort)',
 'after each warehouse load', 'null when no units were sold', 'non_additive', 'lower', 'Operations (to confirm)', true, null),
('inventory_value', 'Inventory value', 'Units on hand times unit cost at the latest snapshot.', 'sum(max(on_hand, 0) * unit_cost)', 'PHP',
 'organization, product and snapshot day', 'core.fact_inventory_snapshot', 'snapshot date', 'after each warehouse load',
 'null for products without a cost', 'semi_additive', 'neutral', 'Operations (to confirm)', true, null),
('days_of_cover', 'Days of cover', 'Available units divided by average daily units sold over the last 28 days.',
 '(on_hand - reserved) / (units sold in 28 days / 28)', 'days', 'organization and product', 'core.fact_inventory_snapshot, core.fact_sales_line',
 'latest snapshot; demand over the 28 days ending on it', 'after each warehouse load', 'null and flagged when there was no demand', 'non_additive', 'neutral',
 'Operations (to confirm)', true, null),
('inventory_turnover', 'Inventory turnover', 'Period cost of goods sold over the average inventory cost of the same period.',
 'cogs / average(snapshot inventory value)', 'ratio', 'organization and period', 'cogs, core.fact_inventory_snapshot', 'period',
 'after each warehouse load', 'null when no snapshot has a cost', 'non_additive', 'higher', 'Operations (to confirm)', true, null),
('sell_through_pct', 'Sell-through', 'Units sold over opening units plus receipts.', 'units sold / (opening units + receipts) * 100', 'percent',
 'organization, product and period', 'needs stock receipts', 'period', 'after each warehouse load', 'null without receipts', 'non_additive', 'higher',
 'Operations (to confirm)', false, 'Stock receipts (supplier, date, quantity) are not in contract v1.3'),
('on_time_delivery_pct', 'On-time delivery', 'Receipts on or before the promised date over eligible receipts.', 'on-time receipts / receipts * 100',
 'percent', 'supplier and period', 'needs stock receipts with promised dates', 'receipt date', 'after each warehouse load', 'null without receipts',
 'non_additive', 'higher', 'Procurement (to confirm)', false, 'Supplier receipts with promised and actual dates are not in contract v1.3'),
('preorder_fulfillment_pct', 'Pre-order fulfillment', 'Fulfilled pre-order units over committed eligible units.', 'fulfilled / committed * 100',
 'percent', 'release and period', 'needs pre-order commitments', 'release date', 'after each warehouse load', 'null without pre-orders',
 'non_additive', 'higher', 'KpopHAVEN operations (to confirm)', false, 'Pre-order commitments, cancellations and fulfilment are not in contract v1.3'),
('data_freshness_hours', 'Data freshness', 'Hours since the newest successful sync of a store.', 'now() - latest successful checkpoint', 'hours',
 'organization', 'integration.sync_checkpoint', 'wall clock', 'continuous', 'null when a store has never synced', 'non_additive', 'lower',
 'Super Admin', true, null),
('cost_coverage_pct', 'Cost coverage', 'Share of net sales whose lines carry a recorded cost.', 'costed net sales / net sales * 100', 'percent',
 'any, computed after summing', 'core.fact_sales_line', 'order date', 'after each warehouse load', 'null when there are no sales', 'non_additive', 'higher',
 'Finance (to confirm)', true, null),
('target_attainment_pct', 'Target attainment', 'Actual over the approved monthly target.', 'actual / target * 100', 'percent', 'organization, metric and month',
 'core.fact_targets, reporting.v_daily_kpis', 'calendar month', 'after each warehouse load', 'null when there is no target', 'non_additive', 'higher',
 'Finance (to confirm)', true, null);

create view api.v_metric_definitions with (security_invoker = true) as
  select metric_code, metric_name, definition, formula, unit, grain, source, time_basis, refresh, null_rule, additivity, better,
         owner, status, available, missing_data, version, updated_at
    from reporting.metric_definition;
grant select on api.v_metric_definitions to authenticated;

-- ---------------------------------------------------------------- 2. returns per product, and the rebuild that fills it
create table reporting.daily_product_returns (
  date_key          int not null references core.dim_date (date_key) on delete restrict,
  org_key           smallint not null references org.organization (org_key) on delete restrict,
  product_key       bigint not null references core.dim_product (product_key) on delete restrict,
  channel_key       smallint not null references core.dim_channel (channel_key) on delete restrict,
  return_lines      int not null check (return_lines >= 0),
  units             int not null check (units >= 0),
  refund_php        numeric(16,2) not null,
  costed_units      int not null check (costed_units >= 0),
  cost_reversal_php numeric(16,2),          -- NULL when no returned line in the group has a cost (never zero by default)
  refreshed_at      timestamptz not null default now(),
  primary key (org_key, date_key, product_key, channel_key)
);
create index daily_product_returns_date_idx on reporting.daily_product_returns (date_key);
create index daily_product_returns_product_idx on reporting.daily_product_returns (product_key);
alter table reporting.daily_product_returns enable row level security;
grant select on reporting.daily_product_returns to authenticated;
create policy active_read on reporting.daily_product_returns for select to authenticated using ((select app.can_see_org(org_key)));

-- Same function as migration 26, plus daily_product_returns in the 'returns' branch.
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
    delete from reporting.daily_product_returns where org_key = p_org and date_key = any (p_dates);
    insert into reporting.daily_product_returns (date_key, org_key, product_key, channel_key, return_lines, units, refund_php,
      costed_units, cost_reversal_php)
    select r.date_key, r.org_key, r.product_key, r.channel_key, count(*), sum(r.return_quantity), sum(r.refund_php),
           coalesce(sum(r.return_quantity) filter (where s.unit_cost is not null), 0),
           sum(case when s.unit_cost is null then null
                    when r.restocked is false then 0
                    else round(r.return_quantity * s.unit_cost * s.fx_rate_to_php, 2) end)
      from core.fact_returns r
      left join core.fact_sales_line s on s.org_key = r.org_key and s.source_order_line_id = r.source_order_line_id
     where r.org_key = p_org and r.date_key = any (p_dates)
     group by r.date_key, r.org_key, r.product_key, r.channel_key;
    get diagnostics m = row_count; n := n + m;
  elsif p_fact = 'expenses' then
    delete from reporting.daily_expenses where org_key = p_org and date_key = any (p_dates);
    insert into reporting.daily_expenses (date_key, org_key, expense_category_key, entries, amount_php, tax_php)
    select date_key, org_key, expense_category_key, count(*), sum(amount_php), sum(tax_php)
      from core.fact_expenses where org_key = p_org and date_key = any (p_dates)
     group by date_key, org_key, expense_category_key;
    get diagnostics n = row_count;
  end if;
  return n;
end $$;
revoke all on function reporting.rebuild(smallint, text, int[]) from public, anon, authenticated;

-- Daily KPIs: the migration 27 columns unchanged and in order, then the recognized (after returns) measures.
create or replace view reporting.v_daily_kpis with (security_invoker = true) as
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
rc as (select date_key, org_key, sum(cost_reversal_php) as cost_reversal_php, sum(units) as units, sum(costed_units) as costed_units
         from reporting.daily_product_returns group by date_key, org_key),
e as (select date_key, org_key, sum(amount_php) as expenses_php, sum(tax_php) as expense_tax_php
        from reporting.daily_expenses group by date_key, org_key),
k as (select date_key, org_key from s union select date_key, org_key from a
      union select date_key, org_key from r union select date_key, org_key from e),
base as (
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
       coalesce(a.adjustment_entries, 0)::int as adjustment_entries,
       coalesce(rc.cost_reversal_php, 0) as cost_reversal_php,
       coalesce(rc.units, 0) - coalesce(rc.costed_units, 0) as returned_units_without_cost,
       coalesce(rc.costed_units, 0) as returned_units_with_cost
  from k
  join core.dim_date d on d.date_key = k.date_key
  join org.organization o on o.org_key = k.org_key
  left join s on s.date_key = k.date_key and s.org_key = k.org_key
  left join a on a.date_key = k.date_key and a.org_key = k.org_key
  left join r on r.date_key = k.date_key and r.org_key = k.org_key
  left join rc on rc.date_key = k.date_key and rc.org_key = k.org_key
  left join e on e.date_key = k.date_key and e.org_key = k.org_key)
select date_key, full_date, org_key, org_code, orders, lines, units, gross_php, discount_php, net_sales_php, tax_php, shipping_php,
       total_php, costed_lines, net_sales_costed_php, cost_coverage_pct, cogs_php, gross_profit_php, gross_margin_pct,
       returned_units, refund_php, tax_refunded_php, expenses_php, operating_profit_php, adjustment_entries,
       -- recognized measures (spec 07): refunds reduce net sales on the return date; returned cost comes back
       net_sales_php - refund_php as net_sales_after_returns_php,
       cost_reversal_php,
       case when cogs_php is not null or returned_units_with_cost > 0 then coalesce(cogs_php, 0) - cost_reversal_php end as cogs_after_returns_php,
       -- a day with only returns still counts when the returned lines carry a cost (otherwise it stays unknown)
       case when gross_profit_php is not null or returned_units_with_cost > 0
            then coalesce(gross_profit_php, 0) - refund_php + cost_reversal_php end as gross_profit_after_returns_php,
       net_sales_costed_php - refund_php as net_sales_costed_after_returns_php,
       returned_units_without_cost
  from base;

create or replace view api.v_daily_kpis with (security_invoker = true) as select * from reporting.v_daily_kpis;

-- ---------------------------------------------------------------- 3. category hierarchy
-- The department each store's categories belong to (from the organization's line of business).
create function core.org_department(p_org_key smallint) returns smallint
language sql stable security definer set search_path = '' as $$
  select d.department_key from core.dim_department d join org.organization o on o.org_key = p_org_key
   where d.department_name = case o.org_code when 'KPOP' then 'K-pop Merchandise' when 'PSG' then 'Sports'
                                             when 'ZPU' then 'Computers and Electronics' else 'Unmapped' end $$;

-- Re-point every product of one organization to the category its own label maps to (or to Unmapped when the label is
-- not mapped). Keeps the store's subcategory name. Returns how many products moved. Facts are untouched: they refer
-- to the product, and summaries are keyed by product, so nothing needs rebuilding.
create function core.apply_category_map(p_org smallint) returns int
language plpgsql security definer set search_path = '' as $$
declare v_unmapped int; v_moved int := 0; r record; v_cat int; v_sub int;
begin
  select category_key into v_unmapped from core.dim_category where org_key = p_org and category_name = 'Unmapped';
  for r in
    select p.product_key, p.source_category, coalesce(sub.subcategory_name, 'General') as subcategory_name, sub.category_key as cur_cat
      from core.dim_product p join core.dim_subcategory sub on sub.subcategory_key = p.subcategory_key
     where p.org_key = p_org and not p.is_placeholder
  loop
    select m.category_key into v_cat from core.category_map m where m.org_key = p_org and m.source_category = r.source_category;
    v_cat := coalesce(v_cat, v_unmapped);
    continue when v_cat is null or v_cat = r.cur_cat;
    insert into core.dim_subcategory (category_key, subcategory_name) values (v_cat, r.subcategory_name)
    on conflict (category_key, subcategory_name) do update set subcategory_name = excluded.subcategory_name
    returning subcategory_key into v_sub;
    update core.dim_product set subcategory_key = v_sub, updated_at = now() where product_key = r.product_key;
    v_moved := v_moved + 1;
  end loop;
  return v_moved;
end $$;
revoke all on function core.org_department(smallint), core.apply_category_map(smallint) from public, anon, authenticated;

-- Seed: each store's own category labels, one to one, under the store's department.
do $$
declare o record; v_moved int; v_total int := 0;
begin
  for o in select org_key from org.organization loop
    insert into core.dim_category (org_key, department_key, category_name)
    select distinct p.org_key, core.org_department(p.org_key), left(btrim(p.source_category), 120)
      from core.dim_product p
     where p.org_key = o.org_key and p.source_category is not null and btrim(p.source_category) <> ''
       and core.org_department(p.org_key) is not null and btrim(p.source_category) <> 'Unmapped'
    on conflict (org_key, category_name) do nothing;
    insert into core.category_map (org_key, source_category, category_key)
    select distinct p.org_key, p.source_category, c.category_key
      from core.dim_product p join core.dim_category c on c.org_key = p.org_key and c.category_name = left(btrim(p.source_category), 120)
     where p.org_key = o.org_key and p.source_category is not null and btrim(p.source_category) <> ''
    on conflict (org_key, source_category) do nothing;
    v_moved := core.apply_category_map(o.org_key);
    v_total := v_total + v_moved;
  end loop;
  perform audit.write_event('warehouse.category_map_seeded', 'core.category_map', null, null, 'success',
    jsonb_build_object('products_moved', v_total, 'rule', 'store label mapped one to one under the store department'), 'system');
end $$;

-- Super Admin: map one store label to a warehouse category (created under the store's department when new).
create function api.admin_map_category(p_org_code text, p_source_category text, p_category_name text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_org smallint; v_cat int; v_moved int; v_dep smallint;
begin
  perform app.admin_gate();
  select org_key into v_org from org.organization where org_code = p_org_code;
  if v_org is null then raise exception 'UNKNOWN_ORGANIZATION' using errcode = 'PT404'; end if;
  if p_source_category is null or length(btrim(p_source_category)) not between 1 and 120
     or p_category_name is null or length(btrim(p_category_name)) not between 1 and 120 then
    raise exception 'BAD_CATEGORY' using errcode = 'PT400';
  end if;
  v_dep := core.org_department(v_org);
  insert into core.dim_category (org_key, department_key, category_name) values (v_org, v_dep, btrim(p_category_name))
  on conflict (org_key, category_name) do update set category_name = excluded.category_name returning category_key into v_cat;
  insert into core.category_map (org_key, source_category, category_key) values (v_org, p_source_category, v_cat)
  on conflict (org_key, source_category) do update set category_key = excluded.category_key, updated_at = now();
  v_moved := core.apply_category_map(v_org);
  perform audit.write_event('warehouse.category_mapped', 'core.category_map', p_source_category, v_org, 'success',
    jsonb_build_object('category', btrim(p_category_name), 'products_moved', v_moved));
  return jsonb_build_object('category_key', v_cat, 'products_moved', v_moved);
end $$;
revoke all on function api.admin_map_category(text, text, text) from public, anon;
grant execute on function api.admin_map_category(text, text, text) to authenticated;

create view api.v_category_map with (security_invoker = true) as
  select o.org_code, m.source_category, c.category_name, d.department_name, m.updated_at,
         (select count(*) from core.dim_product p where p.org_key = m.org_key and p.source_category = m.source_category) as products
    from core.category_map m
    join org.organization o on o.org_key = m.org_key
    join core.dim_category c on c.category_key = m.category_key
    join core.dim_department d on d.department_key = c.department_key;
grant select on api.v_category_map to authenticated;

-- ---------------------------------------------------------------- 5. period KPIs, summed before any ratio
-- One row per visible store plus a portfolio row (org_code = 'ALL'). Ratios come from summed amounts (spec 07:
-- "never average subsidiary margin percentages"). covers_period says whether the store has data on the first and the
-- last day of the period; growth is only given when the store covers both the period and the prior period.
create function api.kpi_summary_v1(p_from date, p_to date, p_org_codes text[] default null) returns jsonb
language plpgsql stable security invoker set search_path = '' as $$
declare v_days int; v_prev_from date; v_prev_to date; v_rows jsonb;
begin
  if not coalesce((select app.is_active()), false) then raise exception 'NOT_ACTIVE' using errcode = 'PT403'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 1830 then
    raise exception 'BAD_DATE_RANGE' using errcode = 'PT400';
  end if;
  v_days := p_to - p_from + 1; v_prev_to := p_from - 1; v_prev_from := p_from - v_days;
  with k as (
    select k.org_code, k.full_date, k.net_sales_php, k.net_sales_after_returns_php, k.refund_php, k.gross_profit_after_returns_php,
           k.net_sales_costed_after_returns_php, k.cogs_after_returns_php, k.orders, k.units, k.returned_units, k.net_sales_costed_php,
           k.expenses_php
      from reporting.v_daily_kpis k
     where k.full_date between v_prev_from and p_to and (p_org_codes is null or k.org_code = any (p_org_codes))
       and (select app.can_see_org(k.org_key))),
  span as (select org_code, min(full_date) filter (where orders > 0) as first_day, max(full_date) filter (where orders > 0) as last_day
             from reporting.v_daily_kpis where (p_org_codes is null or org_code = any (p_org_codes))
              and (select app.can_see_org(org_key)) group by org_code),
  cur as (
    select coalesce(org_code, 'ALL') as org_code,
           sum(net_sales_after_returns_php) as net_sales, sum(net_sales_php) as net_sales_before_returns, sum(refund_php) as refunds,
           sum(gross_profit_after_returns_php) as gross_profit, sum(net_sales_costed_after_returns_php) as costed_net_sales,
           sum(orders) as orders, sum(units) as units, sum(returned_units) as returned_units, sum(expenses_php) as expenses,
           sum(net_sales_costed_php) as costed_before, sum(net_sales_php) as all_before
      from k where full_date between p_from and p_to group by rollup (org_code)),
  prev as (
    select coalesce(org_code, 'ALL') as org_code, sum(net_sales_after_returns_php) as net_sales,
           sum(gross_profit_after_returns_php) as gross_profit, sum(net_sales_costed_after_returns_php) as costed_net_sales
      from k where full_date between v_prev_from and v_prev_to group by rollup (org_code)),
  cov as (
    select org_code, first_day <= v_prev_from and last_day >= p_to as covers_both,
           first_day <= p_from and last_day >= p_to as covers_period, last_day
      from span)
  select coalesce(jsonb_agg(jsonb_build_object(
           'org_code', c.org_code,
           'net_sales', c.net_sales, 'net_sales_before_returns', c.net_sales_before_returns, 'refunds', c.refunds,
           'gross_profit', c.gross_profit,
           'gross_margin_pct', round(100 * c.gross_profit / nullif(c.costed_net_sales, 0), 2),
           'orders', c.orders, 'units', c.units,
           'avg_order_value', round(c.net_sales / nullif(c.orders, 0), 2),
           'return_rate_pct', round(100 * c.returned_units::numeric / nullif(c.units, 0), 2),
           'expense_ratio_pct', round(100 * c.expenses / nullif(c.net_sales, 0), 2),
           'cost_coverage_pct', round(100 * c.costed_before / nullif(c.all_before, 0), 1),
           'prior_net_sales', p.net_sales,
           'prior_gross_margin_pct', round(100 * p.gross_profit / nullif(p.costed_net_sales, 0), 2),
           'sales_growth_pct', case when c.org_code = 'ALL' then
                                      case when not exists (select 1 from cov where not coalesce(cov.covers_both, false))
                                           then round(100 * (c.net_sales - p.net_sales) / nullif(p.net_sales, 0), 2) end
                                    when (select covers_both from cov where cov.org_code = c.org_code)
                                      then round(100 * (c.net_sales - p.net_sales) / nullif(p.net_sales, 0), 2) end,
           'covers_period', case when c.org_code = 'ALL' then not exists (select 1 from cov where not coalesce(cov.covers_period, false))
                                 else (select covers_period from cov where cov.org_code = c.org_code) end,
           'last_sales_day', case when c.org_code = 'ALL' then (select max(last_day) from cov) else (select last_day from cov where cov.org_code = c.org_code) end)
           order by c.org_code = 'ALL', c.org_code), '[]'::jsonb)
    into v_rows
    from cur c left join prev p on p.org_code = c.org_code;
  return jsonb_build_object('version', 1, 'query_id', gen_random_uuid(), 'date_from', p_from, 'date_to', p_to,
    'prior_from', v_prev_from, 'prior_to', v_prev_to, 'currency', 'PHP', 'rows', v_rows,
    'rules', jsonb_build_array('net sales are after returns (refunds on the return date)',
                               'ratios are computed from summed amounts, never averaged',
                               'growth is given only for stores with data across both periods'));
end $$;
revoke all on function api.kpi_summary_v1(date, date, text[]) from public, anon;
grant execute on function api.kpi_summary_v1(date, date, text[]) to authenticated;

-- ---------------------------------------------------------------- backfill the new reporting table from facts
do $$
declare o record; v_dates int[];
begin
  for o in select org_key from org.organization loop
    select coalesce(array_agg(distinct date_key), '{}') into v_dates from core.fact_returns where org_key = o.org_key;
    if cardinality(v_dates) > 0 then perform reporting.rebuild(o.org_key, 'returns', v_dates); end if;
  end loop;
end $$;

select audit.write_event('migration.semantic_layer', 'reporting', null, null, 'success',
  '{"migration":40,"source":"Enterprise BI specification 07 and 11","rules":["net sales after returns on the return date (proposed)","cost of returned units reversed unless not restocked (proposed)","category map seeded one to one with store labels"]}'::jsonb, 'system');
