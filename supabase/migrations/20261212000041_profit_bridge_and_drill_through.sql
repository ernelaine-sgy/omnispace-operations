-- Migration 41: diagnostic analytics (Enterprise BI specification sections 03, 09 and 12).
--
-- api.profit_bridge_v1 answers "why did profit change?": it splits the change in gross profit (after returns) between a
-- prior and a current period into volume, price and product mix, unit cost, discounts and returns, and lists which
-- groups (categories by default) drove the change. The bars reconcile exactly to the two totals: each effect is rounded
-- to the cent and any rounding difference is added to price and mix and reported as rounding_adjustment.
--
-- api.drill_lines_v1 answers "which transactions are behind this number?": the Completed sales lines (or the returns)
-- that make up a selection, paginated, with totals over the WHOLE selection so they can be checked against the cell or
-- bar they came from. Customer identifiers are masked; organization scope is checked again on every call.
--
-- Population, as the KPI dictionary (migration 40): Completed lines that carry a cost; refunds on the return date;
-- cost of returned units reversed unless the store marked them not restocked. Both functions run as the caller
-- (security invoker), so row-level security and app.can_see_org apply to every row they read.

-- One row per Completed sales line with every drill dimension as text, plus line identity and lineage.
create view reporting.v_sales_lines with (security_invoker = true) as
select f.sales_line_key, f.org_key, o.org_code as organization, f.date_key, d.full_date, f.order_ts,
       f.source_order_id, f.source_order_line_id, f.line_no, f.quantity, f.unit_price, f.unit_cost,
       f.gross_php, f.discount_php, f.net_sales_php, f.cogs_php, f.gross_profit_php, f.currency_code,
       dep.department_name as department, cat.category_name as category, sub.subcategory_name as subcategory,
       b.brand_name as brand, p.product_name as product, p.sku, p.source_product_id,
       ch.channel_type as channel, ch.platform, d.year::text as year, d.year_quarter as quarter, d.year_month as month,
       d.full_date::text as day, rg.region_name as region, pv.province_name as province, ci.city_name as city,
       pm.method_name as payment_method, f.customer_key, cu.is_unknown_member as customer_unknown, cu.source_customer_id,
       f.batch_id, f.loaded_at, f.source_updated_at
  from core.fact_sales_line f
  join core.dim_order_status st on st.status_key = f.status_key and st.status_name = 'Completed'
  join org.organization o on o.org_key = f.org_key
  join core.dim_date d on d.date_key = f.date_key
  join core.dim_product p on p.product_key = f.product_key
  join core.dim_subcategory sub on sub.subcategory_key = p.subcategory_key
  join core.dim_category cat on cat.category_key = sub.category_key
  join core.dim_department dep on dep.department_key = cat.department_key
  join core.dim_brand b on b.brand_key = p.brand_key
  join core.dim_channel ch on ch.channel_key = f.channel_key
  join core.dim_city ci on ci.city_key = f.city_key
  join core.dim_province pv on pv.province_key = ci.province_key
  join core.dim_region rg on rg.region_key = pv.region_key
  join core.dim_payment_method pm on pm.payment_method_key = f.payment_method_key
  join core.dim_customer cu on cu.customer_key = f.customer_key;

-- One row per return line with the same dimensions (taken from the product and, for channel, the original sale).
create view reporting.v_return_lines with (security_invoker = true) as
select r.return_key, r.org_key, o.org_code as organization, r.date_key, d.full_date, r.returned_at,
       r.source_return_id, r.source_return_line_id, r.source_order_id, r.source_order_line_id,
       r.return_quantity, r.refund_php, r.tax_refunded_php, r.reason, r.restocked,
       case when s.unit_cost is null then null when r.restocked is false then 0
            else round(r.return_quantity * s.unit_cost * s.fx_rate_to_php, 2) end as cost_reversal_php,
       dep.department_name as department, cat.category_name as category, sub.subcategory_name as subcategory,
       b.brand_name as brand, p.product_name as product, p.sku, p.source_product_id,
       ch.channel_type as channel, ch.platform, d.year::text as year, d.year_quarter as quarter, d.year_month as month,
       d.full_date::text as day, r.batch_id, r.loaded_at
  from core.fact_returns r
  join org.organization o on o.org_key = r.org_key
  join core.dim_date d on d.date_key = r.date_key
  join core.dim_product p on p.product_key = r.product_key
  join core.dim_subcategory sub on sub.subcategory_key = p.subcategory_key
  join core.dim_category cat on cat.category_key = sub.category_key
  join core.dim_department dep on dep.department_key = cat.department_key
  join core.dim_brand b on b.brand_key = p.brand_key
  join core.dim_channel ch on ch.channel_key = r.channel_key
  left join core.fact_sales_line s on s.org_key = r.org_key and s.source_order_line_id = r.source_order_line_id;

grant select on reporting.v_sales_lines, reporting.v_return_lines to authenticated;

-- The allow-list both functions share: dimension name -> column of the two views above.
create function reporting.drill_dimensions() returns text[] language sql immutable set search_path = '' as $$
  select array['organization','department','category','subcategory','brand','product','channel','platform','year',
               'quarter','month','day','region','province','city','payment_method'] $$;

-- The dimensions returns also carry (no location or payment method on a return line).
create function reporting.return_dimensions() returns text[] language sql immutable set search_path = '' as $$
  select array['organization','department','category','subcategory','brand','product','channel','platform','year',
               'quarter','month','day'] $$;

-- Validates a filter object {"<dimension>": ["value", ...]} and returns the matching WHERE fragment. Values are never
-- placed in the SQL: they travel as the bound parameter named by p_param.
create function reporting.filter_sql(p_filters jsonb, p_param text, p_allowed text[]) returns text
language plpgsql immutable set search_path = '' as $$
declare k text; v_sql text := '';
begin
  if p_filters is null then return ''; end if;
  if jsonb_typeof(p_filters) <> 'object' then raise exception 'BAD_FILTERS' using errcode = 'PT400'; end if;
  for k in select jsonb_object_keys(p_filters) loop
    if not (k = any (p_allowed)) then raise exception 'UNKNOWN_FILTER_DIMENSION' using errcode = 'PT400'; end if;
    if jsonb_typeof(p_filters -> k) <> 'array' or jsonb_array_length(p_filters -> k) not between 1 and 200 then
      raise exception 'BAD_FILTER_VALUES' using errcode = 'PT400';
    end if;
    v_sql := v_sql || format(' and %I = any (array(select jsonb_array_elements_text(%s -> %L)))', k, p_param, k);
  end loop;
  return v_sql;
end $$;

revoke all on function reporting.drill_dimensions(), reporting.return_dimensions(), reporting.filter_sql(jsonb, text, text[]) from public, anon;
grant execute on function reporting.drill_dimensions(), reporting.return_dimensions(), reporting.filter_sql(jsonb, text, text[]) to authenticated;

-- ---------------------------------------------------------------- profit bridge
create function api.profit_bridge_v1(
  p_from date, p_to date,
  p_prev_from date default null, p_prev_to date default null,
  p_org_codes text[] default null,
  p_group_by text default 'category',
  p_filters jsonb default '{}'::jsonb
) returns jsonb
language plpgsql stable security invoker set search_path = '' as $$
declare
  v_prev_from date := coalesce(p_prev_from, p_from - (p_to - p_from + 1));
  v_prev_to   date := coalesce(p_prev_to, p_from - 1);
  v_where text; v_sql text; t record; v_groups jsonb; v_cov jsonb;
  vol numeric; pm numeric; cst numeric; dsc numeric; ret numeric; gp0 numeric; gp1 numeric; adj numeric;
  p0 numeric; c0 numeric;
begin
  if not coalesce((select app.is_active()), false) then raise exception 'NOT_ACTIVE' using errcode = 'PT403'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 1830
     or v_prev_to < v_prev_from or v_prev_to - v_prev_from > 1830 then
    raise exception 'BAD_DATE_RANGE' using errcode = 'PT400';
  end if;
  if p_group_by is null or not (p_group_by = any (reporting.return_dimensions())) or p_group_by in ('year','quarter','month','day') then
    raise exception 'BAD_GROUP' using errcode = 'PT400';
  end if;
  if p_org_codes is not null and cardinality(p_org_codes) not between 1 and 20 then raise exception 'BAD_ORGANIZATIONS' using errcode = 'PT400'; end if;
  v_where := reporting.filter_sql(p_filters, '$5', reporting.return_dimensions())
             || ' and ($6::text[] is null or organization = any ($6)) and (select app.can_see_org(org_key))';

  -- Per group and period: units, gross, discounts, cost (costed lines only), refunds and cost reversal.
  v_sql := format($q$
    with s as (
      select %1$I as grp, case when full_date between $1 and $2 then 1 else 0 end as cur,
             sum(quantity) as u, sum(gross_php) as g, sum(discount_php) as d, sum(cogs_php) as c,
             count(*) as lines
        from reporting.v_sales_lines
       where unit_cost is not null and (full_date between $1 and $2 or full_date between $3 and $4) %2$s
       group by 1, 2),
    allsales as (
      select case when full_date between $1 and $2 then 1 else 0 end as cur, sum(net_sales_php) as ns,
             sum(net_sales_php) filter (where unit_cost is not null) as ns_costed
        from reporting.v_sales_lines where (full_date between $1 and $2 or full_date between $3 and $4) %2$s group by 1),
    r as (
      select %1$I as grp, case when full_date between $1 and $2 then 1 else 0 end as cur,
             sum(refund_php) as rf, coalesce(sum(cost_reversal_php), 0) as cr, sum(return_quantity) as ru
        from reporting.v_return_lines
       where (full_date between $1 and $2 or full_date between $3 and $4) %2$s
       group by 1, 2),
    k as (select grp from s union select grp from r),
    g as (
      select k.grp,
             coalesce(s0.u, 0) as u0, coalesce(s0.g, 0) as g0, coalesce(s0.d, 0) as d0, coalesce(s0.c, 0) as c0,
             coalesce(r0.rf, 0) as r0, coalesce(r0.cr, 0) as cr0,
             coalesce(s1.u, 0) as u1, coalesce(s1.g, 0) as g1, coalesce(s1.d, 0) as d1, coalesce(s1.c, 0) as c1,
             coalesce(r1.rf, 0) as r1, coalesce(r1.cr, 0) as cr1
        from k
        left join s s0 on s0.grp is not distinct from k.grp and s0.cur = 0
        left join s s1 on s1.grp is not distinct from k.grp and s1.cur = 1
        left join r r0 on r0.grp is not distinct from k.grp and r0.cur = 0
        left join r r1 on r1.grp is not distinct from k.grp and r1.cur = 1)
    select (select jsonb_agg(to_jsonb(g)) from g) as groups,
           (select jsonb_object_agg(cur::text, jsonb_build_object('net_sales', ns, 'costed', ns_costed)) from allsales) as coverage
  $q$, p_group_by, v_where);
  execute v_sql into v_groups, v_cov using p_from, p_to, v_prev_from, v_prev_to, coalesce(p_filters, '{}'::jsonb), p_org_codes;
  v_groups := coalesce(v_groups, '[]'::jsonb);

  select coalesce(sum((x->>'u0')::numeric), 0) as u0, coalesce(sum((x->>'g0')::numeric), 0) as g0,
         coalesce(sum((x->>'d0')::numeric), 0) as d0, coalesce(sum((x->>'c0')::numeric), 0) as c0,
         coalesce(sum((x->>'r0')::numeric), 0) as r0, coalesce(sum((x->>'cr0')::numeric), 0) as cr0,
         coalesce(sum((x->>'u1')::numeric), 0) as u1, coalesce(sum((x->>'g1')::numeric), 0) as g1,
         coalesce(sum((x->>'d1')::numeric), 0) as d1, coalesce(sum((x->>'c1')::numeric), 0) as c1,
         coalesce(sum((x->>'r1')::numeric), 0) as r1, coalesce(sum((x->>'cr1')::numeric), 0) as cr1
    into t from jsonb_array_elements(v_groups) x;

  gp0 := t.g0 - t.d0 - t.c0 - t.r0 + t.cr0;
  gp1 := t.g1 - t.d1 - t.c1 - t.r1 + t.cr1;
  if t.u0 > 0 and t.u1 > 0 then
    p0 := t.g0 / t.u0; c0 := t.c0 / t.u0;
    vol := round((t.u1 - t.u0) * (p0 - c0), 2);
    pm  := round(t.g1 - t.u1 * p0, 2);
    cst := round(-(t.c1 - t.u1 * c0), 2);
  else
    -- one period has no costed sales: the whole change in sales margin is volume
    vol := (t.g1 - t.c1) - (t.g0 - t.c0); pm := 0; cst := 0;
  end if;
  dsc := -(t.d1 - t.d0);
  ret := -(t.r1 - t.r0) + (t.cr1 - t.cr0);
  adj := (gp1 - gp0) - (vol + pm + cst + dsc + ret);
  pm := pm + adj;

  return jsonb_build_object(
    'version', 1, 'query_id', gen_random_uuid(), 'currency', 'PHP',
    'current', jsonb_build_object('from', p_from, 'to', p_to), 'prior', jsonb_build_object('from', v_prev_from, 'to', v_prev_to),
    'group_by', p_group_by, 'filters', coalesce(p_filters, '{}'::jsonb), 'organizations', to_jsonb(p_org_codes),
    'opening_gross_profit', gp0, 'closing_gross_profit', gp1, 'change', gp1 - gp0,
    'steps', jsonb_build_array(
      jsonb_build_object('key', 'volume', 'label', 'Volume', 'amount', vol,
        'explain', 'More or fewer units, valued at the prior period''s margin per unit'),
      jsonb_build_object('key', 'price_mix', 'label', 'Price and product mix', 'amount', pm,
        'explain', 'Higher or lower selling prices, or a shift toward dearer or cheaper items'),
      jsonb_build_object('key', 'cost', 'label', 'Unit cost', 'amount', cst,
        'explain', 'Higher or lower recorded cost per unit sold'),
      jsonb_build_object('key', 'discounts', 'label', 'Discounts', 'amount', dsc, 'explain', 'More or less given away in discounts'),
      jsonb_build_object('key', 'returns', 'label', 'Returns', 'amount', ret,
        'explain', 'Refunds, less the cost of returned items that went back to stock')),
    'rounding_adjustment', adj,
    'totals', jsonb_build_object(
      'prior', jsonb_build_object('units', t.u0, 'gross_sales', t.g0, 'discounts', t.d0, 'cogs', t.c0, 'refunds', t.r0, 'cost_reversal', t.cr0,
        'net_sales', t.g0 - t.d0 - t.r0, 'gross_profit', gp0,
        'gross_margin_pct', round(100 * gp0 / nullif(t.g0 - t.d0 - t.r0, 0), 2)),
      'current', jsonb_build_object('units', t.u1, 'gross_sales', t.g1, 'discounts', t.d1, 'cogs', t.c1, 'refunds', t.r1, 'cost_reversal', t.cr1,
        'net_sales', t.g1 - t.d1 - t.r1, 'gross_profit', gp1,
        'gross_margin_pct', round(100 * gp1 / nullif(t.g1 - t.d1 - t.r1, 0), 2))),
    'cost_coverage_pct', jsonb_build_object(
      'prior', round(100 * ((v_cov -> '0' ->> 'costed')::numeric) / nullif((v_cov -> '0' ->> 'net_sales')::numeric, 0), 1),
      'current', round(100 * ((v_cov -> '1' ->> 'costed')::numeric) / nullif((v_cov -> '1' ->> 'net_sales')::numeric, 0), 1)),
    'groups', coalesce((
      select jsonb_agg(jsonb_build_object(
               'group', x->>'grp',
               'prior_gross_profit', (x->>'g0')::numeric - (x->>'d0')::numeric - (x->>'c0')::numeric - (x->>'r0')::numeric + (x->>'cr0')::numeric,
               'current_gross_profit', (x->>'g1')::numeric - (x->>'d1')::numeric - (x->>'c1')::numeric - (x->>'r1')::numeric + (x->>'cr1')::numeric,
               'change', ((x->>'g1')::numeric - (x->>'d1')::numeric - (x->>'c1')::numeric - (x->>'r1')::numeric + (x->>'cr1')::numeric)
                       - ((x->>'g0')::numeric - (x->>'d0')::numeric - (x->>'c0')::numeric - (x->>'r0')::numeric + (x->>'cr0')::numeric),
               'prior_net_sales', (x->>'g0')::numeric - (x->>'d0')::numeric - (x->>'r0')::numeric,
               'current_net_sales', (x->>'g1')::numeric - (x->>'d1')::numeric - (x->>'r1')::numeric,
               'prior_margin_pct', round(100 * ((x->>'g0')::numeric - (x->>'d0')::numeric - (x->>'c0')::numeric - (x->>'r0')::numeric + (x->>'cr0')::numeric)
                                   / nullif((x->>'g0')::numeric - (x->>'d0')::numeric - (x->>'r0')::numeric, 0), 2),
               'current_margin_pct', round(100 * ((x->>'g1')::numeric - (x->>'d1')::numeric - (x->>'c1')::numeric - (x->>'r1')::numeric + (x->>'cr1')::numeric)
                                   / nullif((x->>'g1')::numeric - (x->>'d1')::numeric - (x->>'r1')::numeric, 0), 2),
               'prior_units', (x->>'u0')::numeric, 'current_units', (x->>'u1')::numeric)
             order by abs(((x->>'g1')::numeric - (x->>'d1')::numeric - (x->>'c1')::numeric - (x->>'r1')::numeric + (x->>'cr1')::numeric)
                        - ((x->>'g0')::numeric - (x->>'d0')::numeric - (x->>'c0')::numeric - (x->>'r0')::numeric + (x->>'cr0')::numeric)) desc,
                      x->>'grp')
        from jsonb_array_elements(v_groups) x), '[]'::jsonb),
    'rules', jsonb_build_array(
      'Gross profit = sales of lines with a cost - discounts - cost - refunds + cost of restocked returns',
      'Refunds count on the return date', 'Each effect is rounded to the cent; the rounding difference is in price and mix'));
end $$;
revoke all on function api.profit_bridge_v1(date, date, date, date, text[], text, jsonb) from public, anon;
grant execute on function api.profit_bridge_v1(date, date, date, date, text[], text, jsonb) to authenticated;

-- ---------------------------------------------------------------- drill-through
create function api.drill_lines_v1(
  p_from date, p_to date,
  p_org_codes text[] default null,
  p_filters jsonb default '{}'::jsonb,
  p_kind text default 'sales',
  p_sort text default 'date_desc',
  p_page int default 1,
  p_page_size int default 50
) returns jsonb
language plpgsql stable security invoker set search_path = '' as $$
declare v_where text; v_order text; v_rows jsonb; v_tot jsonb; v_sql text;
begin
  if not coalesce((select app.is_active()), false) then raise exception 'NOT_ACTIVE' using errcode = 'PT403'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 1830 then raise exception 'BAD_DATE_RANGE' using errcode = 'PT400'; end if;
  if p_kind is null or p_kind not in ('sales','returns') then raise exception 'BAD_KIND' using errcode = 'PT400'; end if;
  if p_page is null or p_page < 1 or p_page > 10000 or p_page_size is null or p_page_size not between 1 and 200 then
    raise exception 'BAD_PAGE' using errcode = 'PT400';
  end if;
  if p_org_codes is not null and cardinality(p_org_codes) not between 1 and 20 then raise exception 'BAD_ORGANIZATIONS' using errcode = 'PT400'; end if;
  v_where := 'full_date between $1 and $2'
             || reporting.filter_sql(p_filters, '$3', case when p_kind = 'sales' then reporting.drill_dimensions() else reporting.return_dimensions() end)
             || ' and ($4::text[] is null or organization = any ($4)) and (select app.can_see_org(org_key))';
  v_order := case p_sort
    when 'date_desc' then 'full_date desc, organization, source_order_id, ' || case when p_kind = 'sales' then 'line_no' else 'source_return_line_id' end
    when 'date_asc' then 'full_date, organization, source_order_id, ' || case when p_kind = 'sales' then 'line_no' else 'source_return_line_id' end
    when 'amount_desc' then case when p_kind = 'sales' then 'net_sales_php desc, sales_line_key' else 'refund_php desc, return_key' end
    when 'profit_asc' then case when p_kind = 'sales' then 'gross_profit_php nulls last, sales_line_key' else 'refund_php desc, return_key' end
    else null end;
  if v_order is null then raise exception 'BAD_SORT' using errcode = 'PT400'; end if;

  if p_kind = 'sales' then
    v_sql := format($q$
      select (select coalesce(jsonb_agg(row), '[]') from (
                select jsonb_build_object(
                  'organization', organization, 'date', full_date, 'order_id', source_order_id, 'line_no', line_no,
                  'product', product, 'sku', sku, 'category', category, 'subcategory', subcategory, 'brand', brand,
                  'channel', channel, 'payment_method', payment_method, 'city', city,
                  'quantity', quantity, 'unit_price', unit_price, 'discount', discount_php, 'net_sales', net_sales_php,
                  'cogs', cogs_php, 'gross_profit', gross_profit_php,
                  'margin_pct', round(100 * gross_profit_php / nullif(net_sales_php, 0), 2),
                  'customer', case when customer_unknown then 'Walk-in or unknown'
                                   else 'C-' || left(md5(organization || ':' || source_customer_id), 8) end,
                  'batch_id', batch_id, 'loaded_at', loaded_at) as row
                  from reporting.v_sales_lines where %1$s order by %2$s limit $5 offset $6) q),
             (select jsonb_build_object('lines', count(*), 'orders', count(distinct organization || '|' || source_order_id),
                       'units', coalesce(sum(quantity), 0), 'net_sales', coalesce(sum(net_sales_php), 0),
                       'discounts', coalesce(sum(discount_php), 0), 'cogs', sum(cogs_php), 'gross_profit', sum(gross_profit_php))
                from reporting.v_sales_lines where %1$s)
    $q$, v_where, v_order);
  else
    v_sql := format($q$
      select (select coalesce(jsonb_agg(row), '[]') from (
                select jsonb_build_object(
                  'organization', organization, 'date', full_date, 'return_id', source_return_id, 'order_id', source_order_id,
                  'product', product, 'sku', sku, 'category', category, 'subcategory', subcategory, 'brand', brand, 'channel', channel,
                  'quantity', return_quantity, 'refund', refund_php, 'cost_reversal', cost_reversal_php, 'reason', reason,
                  'restocked', restocked, 'batch_id', batch_id, 'loaded_at', loaded_at) as row
                  from reporting.v_return_lines where %1$s order by %2$s limit $5 offset $6) q),
             (select jsonb_build_object('lines', count(*), 'units', coalesce(sum(return_quantity), 0),
                       'refunds', coalesce(sum(refund_php), 0), 'cost_reversal', sum(cost_reversal_php))
                from reporting.v_return_lines where %1$s)
    $q$, v_where, v_order);
  end if;
  execute v_sql into v_rows, v_tot
    using p_from, p_to, coalesce(p_filters, '{}'::jsonb), p_org_codes, p_page_size, (p_page - 1) * p_page_size;

  return jsonb_build_object('version', 1, 'query_id', gen_random_uuid(), 'kind', p_kind, 'currency', 'PHP',
    'date_from', p_from, 'date_to', p_to, 'filters', coalesce(p_filters, '{}'::jsonb), 'organizations', to_jsonb(p_org_codes),
    'page', p_page, 'page_size', p_page_size, 'totals', v_tot,
    'pages', greatest(1, ceil(((v_tot ->> 'lines')::numeric) / p_page_size)::int), 'rows', v_rows,
    'privacy', 'Customer identifiers are replaced by a stable code; names, contacts and addresses are never returned.');
end $$;
revoke all on function api.drill_lines_v1(date, date, text[], jsonb, text, text, int, int) from public, anon;
grant execute on function api.drill_lines_v1(date, date, text[], jsonb, text, text, int, int) to authenticated;

select audit.write_event('migration.diagnostics', 'reporting', null, null, 'success',
  '{"migration":41,"source":"Enterprise BI specification 03, 09, 12","functions":["api.profit_bridge_v1","api.drill_lines_v1"]}'::jsonb, 'system');
