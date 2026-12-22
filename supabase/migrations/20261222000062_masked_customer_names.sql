-- Migration 62: masked customer names in Top Customers, for Executives and Super Admins ("E******** S*").
-- The stores mask the name in their own database before it leaves (source_side/*/050 scripts): OmniSpace never receives
-- or holds a real name. A store sends it as the order-line key customer_name_masked; the loader quarantines any value
-- that is not in masked form, and this database refuses one too (a check on the column, and the loader below ignores it).
--
--  1. core.dim_customer.display_name_masked: each word one letter and 1-9 stars, at most five words. Never on the
--     Unknown member.
--  2. integration._apply (renamed _apply_base, unchanged) gets a wrapper: after an order line loads, a valid masked name
--     on it is stored on that line's customer. A line without the key leaves the stored name as it is.
--  3. api.top_customers_v1: both roles get 'name'. The Executive label is the masked name, or "Customer N" when the
--     store sent none. Everything else is as in migration 61 (same scope, small-group and audit rules).
-- Undo: supabase/rollback/rollback_m62_masked_customer_names.sql.

alter table core.dim_customer add column display_name_masked text;
alter table core.dim_customer add constraint dim_customer_display_name_masked_form
  check (display_name_masked ~ '^[[:alpha:]]\*{1,9}( [[:alpha:]]\*{1,9}){0,4}$' and length(display_name_masked) <= 64);
alter table core.dim_customer add constraint dim_customer_unknown_has_no_name
  check (not (is_unknown_member and display_name_masked is not null));
comment on column core.dim_customer.display_name_masked is
  'The customer''s name as the store masked it before sending (first letter of each word, then stars, e.g. E******** S*). '
  'OmniSpace never receives the real name. Null when the store sends none.';
comment on table core.dim_customer is
  'Anonymous customers only: source_customer_id is the organization''s pseudonymous customer_ref, and display_name_masked '
  'the store-masked name. No real names, e-mails or phones ever. One Unknown member per organization '
  '(source_customer_id = __UNKNOWN__) for sales without a customer.';

alter function integration._apply(text, smallint, uuid, jsonb) rename to _apply_base;  -- keeps its grants (none to API roles)

create function integration._apply(p_entity text, p_org smallint, p_batch uuid, r jsonb) returns text
language plpgsql set search_path = '' as $$
declare
  v_out  text := integration._apply_base(p_entity, p_org, p_batch, r);
  v_ref  text;
  v_name text;
begin
  if p_entity = 'order_lines' and v_out = 'loaded' and r ? 'customer_name_masked' then
    v_ref  := integration._text_or_null(r -> 'customer_ref');
    v_name := integration._text_or_null(r -> 'customer_name_masked');
    -- Only a value in masked form is stored; anything else is ignored (the loader has already quarantined it).
    if v_ref is not null and (v_name is null
        or (v_name ~ '^[[:alpha:]]\*{1,9}( [[:alpha:]]\*{1,9}){0,4}$' and length(v_name) <= 64)) then
      update core.dim_customer set display_name_masked = v_name
       where org_key = p_org and source_customer_id = left(v_ref, 64) and not is_unknown_member
         and display_name_masked is distinct from v_name;
    end if;
  end if;
  return v_out;
end $$;
revoke all on function integration._apply(text, smallint, uuid, jsonb) from public, anon, authenticated;

create or replace function api.top_customers_v1(p_from date, p_to date, p_org_codes text[] default null, p_limit int default 10)
returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_role text; v_limit int; v_from int; v_to int; v_active_from int; v_today int;
  v_min_group constant int := 5;        -- aggregates and lists never describe a group of fewer than 5 customers
  v_org_keys smallint[];
  v_summary jsonb; v_top jsonb; v_orgs jsonb; v_bands jsonb; v_cohorts jsonb; v_activity jsonb; v_places jsonb;
begin
  if (select auth.uid()) is null then raise exception 'UNAUTHENTICATED' using errcode = 'PT401'; end if;
  if app.has_role('super_admin') then v_role := 'super_admin';
  elsif app.has_role('executive') then v_role := 'executive';
  else raise exception 'FORBIDDEN' using errcode = 'PT403';     -- store accounts and inactive users
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 1830 then
    raise exception 'BAD_DATE_RANGE' using errcode = 'PT400';
  end if;
  v_limit := least(greatest(coalesce(p_limit, 10), 1), 50);
  v_from := to_char(p_from, 'YYYYMMDD')::int; v_to := to_char(p_to, 'YYYYMMDD')::int;
  v_active_from := to_char(p_to - 89, 'YYYYMMDD')::int;
  v_today := to_char((now() at time zone 'Asia/Manila')::date, 'YYYYMMDD')::int;

  -- The organizations in view, decided once: the scope rule (app.can_see_org) is not evaluated per sale line.
  select coalesce(array_agg(o.org_key), '{}') into v_org_keys
    from org.organization o
   where (p_org_codes is null or o.org_code = any (p_org_codes)) and app.can_see_org(o.org_key);

  create temp table if not exists pg_temp.tc_cust (
    org_key smallint, customer_key bigint, orders int, net numeric, last_key int, primary key (customer_key)) on commit drop;
  truncate pg_temp.tc_cust;

  -- Spending per identified customer in the period: completed sales on the order day, less refunds on the return day
  -- (only for organizations whose policy says they send returns), exactly as reporting.v_daily_financials counts them.
  insert into pg_temp.tc_cust
  with orgs as (
    select o.org_key, coalesce(p.sends_returns, true) as sends_returns
      from org.organization o left join reporting.financial_policy p on p.org_key = o.org_key
     where o.org_key = any (v_org_keys)),
  s as (
    select f.org_key, f.customer_key, count(distinct f.source_order_id)::int as orders, sum(f.net_sales_php) as net,
           max(f.date_key) as last_key
      from core.fact_sales_line f
      join orgs using (org_key)
      join core.dim_order_status st on st.status_key = f.status_key and st.status_name = 'Completed'
      join core.dim_customer c on c.customer_key = f.customer_key and not c.is_unknown_member
     where f.date_key between v_from and v_to
     group by f.org_key, f.customer_key),
  r as (
    select l.org_key, l.customer_key, sum(x.refund_php) as refunds
      from core.fact_returns x
      join orgs o on o.org_key = x.org_key and o.sends_returns
      join core.fact_sales_line l on l.org_key = x.org_key and l.source_order_line_id = x.source_order_line_id
      join core.dim_customer c on c.customer_key = l.customer_key and not c.is_unknown_member
     where x.date_key between v_from and v_to
     group by l.org_key, l.customer_key)
  select coalesce(s.org_key, r.org_key), coalesce(s.customer_key, r.customer_key), coalesce(s.orders, 0),
         coalesce(s.net, 0) - coalesce(r.refunds, 0), s.last_key
    from s full join r on r.customer_key = s.customer_key;

  -- Organization lines: total net sales from the financial layer, and how much of it belongs to identified customers.
  select coalesce(jsonb_agg(jsonb_build_object(
           'org_code', o.org_code, 'org_name', o.org_name,
           'net_sales_php', round(coalesce(t.net, 0), 2),
           'identified_net_sales_php', round(coalesce(c.net, 0), 2),
           'identified_share_pct', case when coalesce(t.net, 0) > 0 then round(100 * coalesce(c.net, 0) / t.net, 1) end,
           'customers', coalesce(c.n, 0),
           'sends_customer_key', exists (select 1 from core.dim_customer d where d.org_key = o.org_key and not d.is_unknown_member))
           order by o.org_key), '[]'::jsonb)
    into v_orgs
    from org.organization o
    left join (select org_key, sum(net_sales_php) as net from reporting.v_daily_financials
                where date_key between v_from and v_to and org_key = any (v_org_keys) group by org_key) t on t.org_key = o.org_key
    left join (select org_key, sum(net) as net, count(*) filter (where orders > 0) as n from pg_temp.tc_cust group by org_key) c
           on c.org_key = o.org_key
   where o.org_key = any (v_org_keys) and o.registry_status <> 'pending';

  -- Ranked list: customers with a completed order in the period, highest spending first. An organization with fewer
  -- than five such customers is left out of the list, so a row can never single out one of a handful of buyers.
  create temp table if not exists pg_temp.tc_rank (rnk int, org_key smallint, customer_key bigint, orders int, net numeric,
    last_key int) on commit drop;
  truncate pg_temp.tc_rank;
  insert into pg_temp.tc_rank
  select row_number() over (order by c.net desc, c.orders desc, c.customer_key)::int, c.org_key, c.customer_key, c.orders, c.net, c.last_key
    from pg_temp.tc_cust c
   where c.orders > 0
     and c.org_key in (select org_key from pg_temp.tc_cust where orders > 0 group by org_key having count(*) >= v_min_group)
   order by c.net desc, c.orders desc, c.customer_key
   limit v_limit;

  with tot as (select sum(net) filter (where orders > 0) as net from pg_temp.tc_cust)
  select case when v_role = 'executive' then
           -- Executive: anonymized analytics. A rank and the masked name (first letter of each word) instead of any
           -- identifier; no location, dates or status per row.
           coalesce(jsonb_agg(jsonb_build_object(
             'rank', k.rnk, 'label', coalesce(dc.display_name_masked, 'Customer ' || k.rnk),
             'name', dc.display_name_masked, 'org_code', o.org_code, 'org_name', o.org_name,
             'net_sales_php', round(k.net, 2), 'orders', k.orders,
             'avg_order_php', round(k.net / nullif(k.orders, 0), 2),
             'share_pct', case when tot.net > 0 then round(100 * k.net / tot.net, 2) end) order by k.rnk), '[]'::jsonb)
         else
           -- Super Admin: customer account monitoring under a pseudonym and the masked name. Contact details are not
           -- held; purchase history (order lines, products) is restricted and not returned.
           coalesce(jsonb_agg(jsonb_build_object(
             'rank', k.rnk,
             'customer_id', reporting._customer_pseudonym(o.org_key, o.org_code, dc.source_customer_id),
             'name', dc.display_name_masked,
             'org_code', o.org_code, 'org_name', o.org_name,
             'net_sales_php', round(k.net, 2), 'orders', k.orders,
             'avg_order_php', round(k.net / nullif(k.orders, 0), 2),
             'share_pct', case when tot.net > 0 then round(100 * k.net / tot.net, 2) end,
             'lifetime_orders', lt.orders, 'lifetime_net_sales_php', round(lt.net, 2),
             'first_order_date', dc.first_order_date,
             'last_order_date', to_date(lt.last_key::text, 'YYYYMMDD'),
             'account_status', case when lt.last_key >= v_active_from then 'Active' else 'Inactive' end,
             'location', loc.place) order by k.rnk), '[]'::jsonb)
         end
    into v_top
    from pg_temp.tc_rank k
    cross join tot
    join org.organization o on o.org_key = k.org_key
    join core.dim_customer dc on dc.customer_key = k.customer_key
    left join lateral (
      select count(distinct f.source_order_id)::int as orders,
             sum(f.net_sales_php) - coalesce((
               select sum(x.refund_php) from core.fact_returns x
                 join core.fact_sales_line l on l.org_key = x.org_key and l.source_order_line_id = x.source_order_line_id
                 join reporting.financial_policy fp on fp.org_key = x.org_key and fp.sends_returns
                where l.customer_key = k.customer_key and x.date_key <= v_today), 0) as net,
             max(f.date_key) filter (where f.date_key <= v_to) as last_key
        from core.fact_sales_line f
        join core.dim_order_status st on st.status_key = f.status_key and st.status_name = 'Completed'
       where f.customer_key = k.customer_key and f.date_key <= v_today) lt on true
    left join lateral (
      select ci.city_name || ', ' || pr.province_name as place
        from core.fact_sales_line f
        join core.dim_city ci on ci.city_key = f.city_key
        join core.dim_province pr on pr.province_key = ci.province_key
       where f.customer_key = k.customer_key and ci.city_name <> 'Unknown'
       group by ci.city_name, pr.province_name
       order by count(*) desc, max(f.date_key) desc
       limit 1) loc on true;

  -- Aggregates for both roles. A group of fewer than five customers shows no count (null, marked "fewer than 5").
  select jsonb_agg(jsonb_build_object('band', b.label,
           'customers', case when coalesce(x.n, 0) >= v_min_group or coalesce(x.n, 0) = 0 then coalesce(x.n, 0) end,
           'net_sales_php', case when coalesce(x.n, 0) >= v_min_group then round(x.net, 2) end,
           'suppressed', coalesce(x.n, 0) between 1 and v_min_group - 1) order by b.ord)
    into v_bands
    from (values (1, 'Under ₱1,000', 0::numeric, 1000::numeric), (2, '₱1,000 to ₱4,999', 1000, 5000),
                 (3, '₱5,000 to ₱19,999', 5000, 20000), (4, '₱20,000 to ₱99,999', 20000, 100000),
                 (5, '₱100,000 or more', 100000, null)) b(ord, label, lo, hi)
    left join lateral (select count(*) as n, sum(net) as net from pg_temp.tc_cust
                        where orders > 0 and net >= b.lo and (b.hi is null or net < b.hi)) x on true;

  -- "Date registered", aggregated: OmniSpace has no sign-up date, so customers are grouped by the year of their first
  -- order (the earliest completed sale the store sent).
  select coalesce(jsonb_agg(jsonb_build_object('first_order_year', y.yr,
           'customers', case when y.n >= v_min_group then y.n end, 'suppressed', y.n < v_min_group) order by y.yr), '[]'::jsonb)
    into v_cohorts
    from (select extract(year from dc.first_order_date)::int as yr, count(*) as n
            from pg_temp.tc_cust c join core.dim_customer dc using (customer_key)
           where c.orders > 0 group by 1) y;

  -- "Account status", aggregated: stores send no account status, so status is read from orders: Active means a
  -- completed order in the 90 days up to the end of the period.
  select jsonb_build_object(
           'active', case when a.act >= v_min_group or a.act = 0 then a.act end,
           'inactive', case when a.inact >= v_min_group or a.inact = 0 then a.inact end,
           'rule', 'Active: a completed order in the 90 days up to ' || to_char(p_to, 'YYYY-MM-DD') || '.')
    into v_activity
    from (select count(*) filter (where z.last_key >= v_active_from) as act,
                 count(*) filter (where z.last_key < v_active_from) as inact
            from (select f.customer_key, max(f.date_key) as last_key
                    from core.fact_sales_line f
                    join core.dim_order_status st on st.status_key = f.status_key and st.status_name = 'Completed'
                    join core.dim_customer dc on dc.customer_key = f.customer_key and not dc.is_unknown_member
                   where f.date_key <= v_to and f.org_key = any (v_org_keys)
                   group by f.customer_key) z) a;

  -- City and province, aggregated: customers with an order in the period, by the place on their orders.
  select coalesce(jsonb_agg(jsonb_build_object('province', p.province_name, 'city', p.city_name,
           'customers', p.n) order by p.n desc, p.province_name, p.city_name), '[]'::jsonb)
    into v_places
    from (select pr.province_name, ci.city_name, count(distinct f.customer_key) as n
            from core.fact_sales_line f
            join pg_temp.tc_cust c on c.customer_key = f.customer_key and c.orders > 0
            join core.dim_order_status st on st.status_key = f.status_key and st.status_name = 'Completed'
            join core.dim_city ci on ci.city_key = f.city_key and ci.city_name <> 'Unknown'
            join core.dim_province pr on pr.province_key = ci.province_key
           where f.date_key between v_from and v_to
           group by pr.province_name, ci.city_name
          having count(distinct f.customer_key) >= v_min_group) p;

  select jsonb_build_object(
           'customers', count(*) filter (where orders > 0),
           'repeat_customers', count(*) filter (where orders >= 2),
           'repeat_rate_pct', round(100.0 * count(*) filter (where orders >= 2) / nullif(count(*) filter (where orders > 0), 0), 1),
           'identified_net_sales_php', round(coalesce(sum(net) filter (where orders > 0), 0), 2),
           'avg_spend_per_customer_php', round(sum(net) filter (where orders > 0) / nullif(count(*) filter (where orders > 0), 0), 2),
           'top_net_sales_php', (select round(coalesce(sum(net), 0), 2) from pg_temp.tc_rank),
           'top_share_pct', (select round(100 * sum(k.net) / nullif((select sum(net) from pg_temp.tc_cust where orders > 0), 0), 1)
                               from pg_temp.tc_rank k))
    into v_summary
    from pg_temp.tc_cust;

  if v_role = 'super_admin' then
    perform audit.write_event('customer.top_customers_viewed', 'api.top_customers_v1', null, null, 'success',
      jsonb_build_object('from', p_from, 'to', p_to, 'organizations', to_jsonb(p_org_codes), 'rows', jsonb_array_length(v_top)));
  end if;

  return jsonb_build_object(
    'role', v_role, 'from', p_from, 'to', p_to, 'limit', v_limit, 'min_group', v_min_group,
    'summary', v_summary, 'organizations', v_orgs, 'top', v_top,
    'spend_bands', v_bands, 'first_order_years', v_cohorts, 'activity', v_activity, 'places', v_places,
    'privacy', case when v_role = 'executive' then jsonb_build_object(
        'customer_id', 'hidden: ranks only', 'full_name', 'masked: first letter of each word', 'phone', 'hidden', 'email', 'hidden',
        'home_address', 'hidden', 'location', 'aggregated', 'date_registered', 'aggregated', 'account_status', 'aggregated',
        'purchase_history', 'anonymized analytics', 'total_spending', 'anonymized analytics', 'password', 'prohibited')
      else jsonb_build_object(
        'customer_id', 'pseudonymized', 'full_name', 'masked: first letter of each word', 'phone', 'restricted: not held by OmniSpace',
        'email', 'restricted: not held by OmniSpace', 'home_address', 'restricted: not held by OmniSpace',
        'location', 'allowed: city and province from orders', 'date_registered', 'allowed: first order date',
        'account_status', 'allowed: read from orders', 'purchase_history', 'restricted: not returned',
        'total_spending', 'pseudonymized', 'password', 'prohibited') end);
end $$;
revoke all on function api.top_customers_v1(date, date, text[], int) from public, anon;
grant execute on function api.top_customers_v1(date, date, text[], int) to authenticated;

select audit.write_event('migration.masked_customer_names', 'migration', '62', null, 'success', '{}'::jsonb, 'system');
