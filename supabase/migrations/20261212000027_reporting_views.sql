-- Milestone 5 / migration 27: the reporting views of System Documentation 20.7, following the KPI rules of 21.4 and
-- amendment A1 (proposed). All are security_invoker: what a reader sees is decided by RLS on the tables underneath.
-- Every amount is PHP; USD display is a front-end conversion with fx_rate (20.9).

-- Signed Super Admin corrections per day, organization and measure (20.7 "daily_adjustments").
create view reporting.daily_adjustments with (security_invoker = true) as
  select date_key, org_key, measure, count(*) as entries, sum(amount_php) as amount_php
    from core.fact_adjustment group by date_key, org_key, measure;

-- One row per day and organization with every headline measure, adjustments included (20.7 "v_daily_kpis").
-- Cost measures follow A1: computed over costed lines only, NULL (never 0) when no line of the day has a cost, and
-- always next to cost_coverage_pct. Adjustments: net_sales/discount/tax/shipping/expense/refund adjust their measure;
-- a cogs adjustment adjusts cogs and gross profit. A net_sales adjustment changes net sales and total collected, not
-- gross profit (a correction of revenue says nothing about its cost).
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

-- Net sales (and the other target metrics) against the monthly target (20.7 "v_target_vs_actual", 21.4 Target
-- attainment). A month with no target shows no attainment.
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

-- Walk-in versus online share per organization and month, by orders and by net sales (20.7, 21.4: shares add to 100
-- percent; a channel with no sales shows 0, not missing). Unmapped is its own row so the shares still add to 100.
create view reporting.v_channel_share_monthly with (security_invoker = true) as
with months as (select distinct oc.org_key, d.year_month from reporting.daily_org_channel oc join core.dim_date d using (date_key)),
types as (select unnest(array['Walk-in','Online','Unmapped']) as channel_type),
agg as (
  select oc.org_key, d.year_month, c.channel_type, sum(oc.orders) as orders, sum(oc.net_sales_php) as net_sales_php
    from reporting.daily_org_channel oc join core.dim_date d using (date_key) join core.dim_channel c using (channel_key)
   group by oc.org_key, d.year_month, c.channel_type),
g as (
  select m.org_key, m.year_month, t.channel_type, coalesce(a.orders, 0) as orders, coalesce(a.net_sales_php, 0) as net_sales_php
    from months m cross join types t
    left join agg a on a.org_key = m.org_key and a.year_month = m.year_month and a.channel_type = t.channel_type)
select g.org_key, o.org_code, g.year_month, g.channel_type, g.orders::int as orders, g.net_sales_php,
       case when sum(g.orders) over w > 0 then round(100.0 * g.orders / sum(g.orders) over w, 2) else 0 end as orders_share_pct,
       case when sum(g.net_sales_php) over w > 0 then round(100.0 * g.net_sales_php / sum(g.net_sales_php) over w, 2) else 0 end as net_sales_share_pct
  from g join org.organization o on o.org_key = g.org_key
window w as (partition by g.org_key, g.year_month);

create view reporting.v_channel_share_monthly_company with (security_invoker = true) as
with g as (select year_month, channel_type, sum(orders) as orders, sum(net_sales_php) as net_sales_php
             from reporting.v_channel_share_monthly group by year_month, channel_type)
select year_month, channel_type, orders::int as orders, net_sales_php,
       case when sum(orders) over w > 0 then round(100.0 * orders / sum(orders) over w, 2) else 0 end as orders_share_pct,
       case when sum(net_sales_php) over w > 0 then round(100.0 * net_sales_php / sum(net_sales_php) over w, 2) else 0 end as net_sales_share_pct
  from g window w as (partition by year_month);

-- Latest REAL stock per product (20.7 "v_inventory_current", 21.4). Only the newest snapshot date each organization
-- actually sent; nothing is estimated or carried forward. Empty until an adapter sends snapshots.
create view reporting.v_inventory_current with (security_invoker = true) as
with latest as (select org_key, max(date_key) as date_key from core.fact_inventory_snapshot group by org_key),
sold as (
  select f.org_key, f.product_key, sum(f.quantity) as units_30d
    from core.fact_sales_line f
    join core.dim_order_status s using (status_key)
    join latest l on l.org_key = f.org_key
    join core.dim_date dl on dl.date_key = l.date_key
    join core.dim_date df on df.date_key = f.date_key
   where s.status_name = 'Completed' and df.full_date between dl.full_date - 29 and dl.full_date
   group by f.org_key, f.product_key)
select i.org_key, o.org_code, i.date_key as snapshot_date_key, d.full_date as snapshot_date, i.product_key,
       p.source_product_id, p.sku, p.product_name, i.quantity_on_hand, i.quantity_reserved, i.reorder_level,
       case when i.quantity_on_hand <= 0 then 'Out of stock'
            when i.reorder_level is not null and i.quantity_on_hand <= i.reorder_level then 'Low stock'
            else 'In stock' end as stock_status,
       i.reorder_level is null as reorder_level_missing,
       coalesce(sold.units_30d, 0)::int as units_sold_30d,
       case when coalesce(sold.units_30d, 0) > 0 then round(i.quantity_on_hand / (sold.units_30d / 30.0), 1) end as days_of_inventory,
       case when i.reorder_level is not null then greatest(0, 2 * i.reorder_level - i.quantity_on_hand) end as suggested_replenishment,
       i.cost_basis, i.inventory_value_php
  from core.fact_inventory_snapshot i
  join latest l on l.org_key = i.org_key and l.date_key = i.date_key
  join org.organization o on o.org_key = i.org_key
  join core.dim_date d on d.date_key = i.date_key
  join core.dim_product p on p.product_key = i.product_key
  left join sold on sold.org_key = i.org_key and sold.product_key = i.product_key;

-- Rejected rows with reasons (20.7 "v_quarantine"); RLS on the quarantine table limits it to Super Admins.
create view reporting.v_quarantine with (security_invoker = true) as
  select q.quarantine_id, q.batch_id, q.org_key, o.org_code, q.entity, q.source_record_key, q.reasons, q.status,
         q.received_at, q.reviewed_at, q.review_note
    from integration.quarantine_record q join org.organization o on o.org_key = q.org_key;
