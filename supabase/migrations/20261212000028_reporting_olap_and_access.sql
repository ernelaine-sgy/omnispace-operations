-- Milestone 5 / migration 28: the OLAP query function (20.7, 4.5, 5.1, 5.2) and who can read the reporting layer.
-- The OLAP Explorer sends dimension and measure NAMES, never SQL. Every name is looked up in a fixed allow-list; only
-- the looked-up column names and expressions (written here, not by the caller) are placed in the query, and filter
-- values travel as a bound parameter. Modes: group (also drill-down, slice, dice, pivot), rollup and cube; in rollup
-- and cube every dimension gets a flag marking subtotal rows, so a real empty value is never mistaken for a total.
-- Population: Completed sales lines (21.4). Cost measures follow amendment A1 (proposed): never computed with cost 0,
-- margin over costed net sales, and cost_coverage_pct available next to them.

-- Flat view the OLAP function reads: one row per Completed sales line with every allow-listed dimension as text.
create view reporting.v_olap_sales with (security_invoker = true) as
select f.org_key, f.date_key, d.full_date, f.source_order_id, f.quantity, f.unit_cost,
       f.gross_php, f.discount_php, f.net_sales_php, f.tax_php, f.shipping_php, f.total_php, f.cogs_php, f.gross_profit_php,
       o.org_code as organization, dep.department_name as department, cat.category_name as category,
       sub.subcategory_name as subcategory, b.brand_name as brand, p.product_name as product,
       ch.channel_type as channel, ch.platform, d.year::text as year, d.year_quarter as quarter, d.year_month as month,
       d.full_date::text as day, rg.region_name as region, pv.province_name as province, ci.city_name as city,
       pm.method_name as payment_method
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
  join core.dim_payment_method pm on pm.payment_method_key = f.payment_method_key;

create function api.olap(
  p_dimensions text[],
  p_measures   text[],
  p_mode       text,
  p_date_from  date,
  p_date_to    date,
  p_filters    jsonb default '{}'::jsonb,
  p_limit      int   default 1000
) returns jsonb
language plpgsql stable security invoker set search_path = '' as $$
declare
  c_dims constant text[] := array['organization','department','category','subcategory','brand','product','channel',
    'platform','year','quarter','month','day','region','province','city','payment_method'];
  c_measures constant jsonb := jsonb_build_object(
    'net_sales',        'sum(net_sales_php)',
    'gross_sales',      'sum(gross_php)',
    'discounts',        'sum(discount_php)',
    'taxes',            'sum(tax_php)',
    'shipping',         'sum(shipping_php)',
    'total_collected',  'sum(total_php)',
    'cogs',             'sum(cogs_php)',
    'gross_profit',     'sum(gross_profit_php)',
    'gross_margin_pct', 'round(100 * sum(gross_profit_php) / nullif(sum(net_sales_php) filter (where unit_cost is not null), 0), 2)',
    'cost_coverage_pct','round(100 * coalesce(sum(net_sales_php) filter (where unit_cost is not null), 0) / nullif(sum(net_sales_php), 0), 1)',
    'units',            'sum(quantity)',
    'orders',           'count(distinct organization || ''|'' || source_order_id)',
    'lines',            'count(*)',
    'avg_order_value',  'round(sum(net_sales_php) / nullif(count(distinct organization || ''|'' || source_order_id), 0), 2)');
  v_select text[] := '{}'; v_group text; v_order text; v_where text := 'full_date between $1 and $2';
  v_sql text; v_rows jsonb; v_n int; k text; d text; m text;
begin
  if not coalesce((select app.is_active()), false) then
    raise exception 'NOT_ACTIVE' using errcode = 'PT403';
  end if;
  if p_mode is null or p_mode not in ('group','rollup','cube') then raise exception 'BAD_MODE' using errcode = 'PT400'; end if;
  if p_dimensions is null or cardinality(p_dimensions) > 6 then raise exception 'BAD_DIMENSIONS' using errcode = 'PT400'; end if;
  if p_measures is null or cardinality(p_measures) not between 1 and 14 then raise exception 'BAD_MEASURES' using errcode = 'PT400'; end if;
  if (select count(*) <> count(distinct x) from unnest(p_dimensions) x) or (select count(*) <> count(distinct x) from unnest(p_measures) x) then
    raise exception 'DUPLICATE_NAME' using errcode = 'PT400';
  end if;
  foreach d in array p_dimensions loop
    if d is null or not (d = any (c_dims)) then raise exception 'UNKNOWN_DIMENSION' using errcode = 'PT400'; end if;
  end loop;
  foreach m in array p_measures loop
    if m is null or not (c_measures ? m) then raise exception 'UNKNOWN_MEASURE' using errcode = 'PT400'; end if;
  end loop;
  if p_date_from is null or p_date_to is null or p_date_to < p_date_from or p_date_to - p_date_from > 1830 then
    raise exception 'BAD_DATE_RANGE' using errcode = 'PT400';
  end if;
  if p_limit is null or p_limit not between 1 and 5000 then raise exception 'BAD_LIMIT' using errcode = 'PT400'; end if;
  if p_filters is null or jsonb_typeof(p_filters) <> 'object' then raise exception 'BAD_FILTERS' using errcode = 'PT400'; end if;

  -- filters: {"<allow-listed dimension>": ["value", ...]}; values are compared as text through the bound parameter $3
  for k in select jsonb_object_keys(p_filters) loop
    if not (k = any (c_dims)) then raise exception 'UNKNOWN_FILTER_DIMENSION' using errcode = 'PT400'; end if;
    if jsonb_typeof(p_filters -> k) <> 'array' or jsonb_array_length(p_filters -> k) not between 1 and 200 then
      raise exception 'BAD_FILTER_VALUES' using errcode = 'PT400';
    end if;
    v_where := v_where || format(' and %I = any (array(select jsonb_array_elements_text($3 -> %L)))', k, k);
  end loop;

  foreach d in array p_dimensions loop
    v_select := v_select || format('%I', d);
    if p_mode <> 'group' then v_select := v_select || format('grouping(%I) = 1 as %I', d, d || '_is_total'); end if;
  end loop;
  foreach m in array p_measures loop
    v_select := v_select || format('%s as %I', c_measures ->> m, m);
  end loop;

  if cardinality(p_dimensions) = 0 then
    v_group := ''; v_order := '';
  else
    v_group := ' group by ' || case p_mode when 'rollup' then 'rollup (' when 'cube' then 'cube (' else '' end
               || (select string_agg(format('%I', x), ', ') from unnest(p_dimensions) x)
               || case when p_mode = 'group' then '' else ')' end;
    v_order := ' order by ' || (select string_agg(format('%I nulls last', x), ', ') from unnest(p_dimensions) x);
  end if;

  v_sql := format('select coalesce(jsonb_agg(to_jsonb(q)), ''[]'') from (select %s from reporting.v_olap_sales where %s%s%s limit %s) q',
                  array_to_string(v_select, ', '), v_where, v_group, v_order, p_limit + 1);
  execute v_sql into v_rows using p_date_from, p_date_to, p_filters;
  v_n := jsonb_array_length(v_rows);
  if v_n > p_limit then v_rows := v_rows - (v_n - 1); end if;
  return jsonb_build_object('mode', p_mode, 'dimensions', to_jsonb(p_dimensions), 'measures', to_jsonb(p_measures),
    'date_from', p_date_from, 'date_to', p_date_to, 'truncated', v_n > p_limit,
    'row_count', least(v_n, p_limit), 'rows', v_rows);
end $$;
revoke all on function api.olap(text[], text[], text, date, date, jsonb, int) from public, anon;
grant execute on function api.olap(text[], text[], text, date, date, jsonb, int) to authenticated;

-- ---------------------------------------------------------------- access
alter table reporting.daily_org_channel   enable row level security;
alter table reporting.daily_product_sales enable row level security;
alter table reporting.daily_returns       enable row level security;
alter table reporting.daily_expenses      enable row level security;
grant usage on schema reporting to authenticated;
do $$ declare t text; begin
  foreach t in array array['reporting.daily_org_channel','reporting.daily_product_sales','reporting.daily_returns','reporting.daily_expenses'] loop
    execute format('grant select on %s to authenticated', t);
    execute format('create policy active_read on %s for select to authenticated using ((select app.is_active()))', t);
  end loop;
end $$;
grant select on reporting.daily_adjustments, reporting.v_daily_kpis, reporting.v_target_vs_actual,
  reporting.v_channel_share_monthly, reporting.v_channel_share_monthly_company, reporting.v_inventory_current,
  reporting.v_quarantine, reporting.v_olap_sales to authenticated;

-- What the browser reads (the api schema is the only exposed one).
create view api.v_daily_kpis with (security_invoker = true) as select * from reporting.v_daily_kpis;
create view api.v_target_vs_actual with (security_invoker = true) as select * from reporting.v_target_vs_actual;
create view api.v_channel_share_monthly with (security_invoker = true) as select * from reporting.v_channel_share_monthly;
create view api.v_channel_share_monthly_company with (security_invoker = true) as select * from reporting.v_channel_share_monthly_company;
create view api.v_inventory_current with (security_invoker = true) as select * from reporting.v_inventory_current;
grant select on api.v_daily_kpis, api.v_target_vs_actual, api.v_channel_share_monthly, api.v_channel_share_monthly_company,
  api.v_inventory_current to authenticated;

select audit.write_event('migration.reporting', 'reporting', null, null, 'success',
  '{"milestone":5,"source":"System Documentation 20.7, 21.4","amendment":"A1 cost coverage (proposed)",
    "olap":"allow-listed names only; group, rollup, cube"}'::jsonb, 'system');
