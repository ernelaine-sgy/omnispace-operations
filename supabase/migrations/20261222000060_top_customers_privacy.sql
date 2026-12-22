-- Migration 60: Top Customers, with the customer privacy rules enforced in the database by role.
--
-- What the stores send (contract v1.3, checked against the live warehouse on 21 Dec 2026): one opaque customer_ref per
-- sale line (an e-mail address or phone number is rejected by the contract), and the order's city and province. No
-- name, phone, e-mail, home address, password, registration date or account status ever reaches OmniSpace. Today only
-- ProGear (PSG) fills customer_ref; KpopHAVEN and ZPU send none, so all their sales sit under the Unknown member.
--
-- The privacy table this follows (Executive / Super Admin):
--   Customer ID      pseudonymized / pseudonymized      -> Executive gets a rank only; Super Admin a keyed pseudonym
--   Name, phone, e-mail, home address   hidden / restricted or masked -> never held, never returned
--   City / province, date registered, account status   aggregated / allowed when necessary
--   Purchase history  anonymized analytics / restricted  -> no order lines are returned to anyone
--   Total spending    anonymized analytics / pseudonymized
--   Password          prohibited / prohibited            -> never held
--
-- 1. privacy.customer_pseudonym_secret: one random key in a schema no API role can even see. The pseudonym is an HMAC-SHA256 of
--    the organization and its customer_ref under that key, so nobody can rebuild it from a store's own customer codes.
-- 2. reporting._customer_pseudonym(): the HMAC, callable only from inside the database.
-- 3. api.top_customers_v1(from, to, organizations, limit): the one way the screens read customers. It checks the
--    caller's role and returns a different shape for each (see the function's comment). Store accounts are refused.
--    Spending is net sales after returns, the same rule as reporting.v_daily_financials (migration 57).
-- Nothing here changes or deletes a fact row.

-- ---------------------------------------------------------------- 1. the pseudonym key
create schema privacy;
revoke all on schema privacy from public, anon, authenticated;
comment on schema privacy is 'Keys behind pseudonyms. No API role has usage on this schema.';
create table privacy.customer_pseudonym_secret (
  id         boolean primary key default true check (id),
  secret     text not null check (length(secret) >= 32),
  created_at timestamptz not null default now()
);
alter table privacy.customer_pseudonym_secret enable row level security;   -- no policies: nobody reads it through the API
revoke all on privacy.customer_pseudonym_secret from public, anon, authenticated;
comment on table privacy.customer_pseudonym_secret is
  'The key behind customer pseudonyms (ORG-CUS-…). Not readable by any signed-in user. Replacing it changes every pseudonym.';
insert into privacy.customer_pseudonym_secret (secret)
  values (replace(gen_random_uuid()::text || gen_random_uuid()::text || gen_random_uuid()::text, '-', ''));

-- ---------------------------------------------------------------- 2. the pseudonym
create function reporting._customer_pseudonym(p_org_key smallint, p_org_code text, p_source_customer_id text) returns text
language plpgsql stable security definer set search_path = '' as $$
declare v_schema text; v_key text; v_hex text;
begin
  select n.nspname into v_schema from pg_extension e join pg_namespace n on n.oid = e.extnamespace where e.extname = 'pgcrypto';
  if v_schema is null then raise exception 'PGCRYPTO_MISSING' using errcode = 'PT500'; end if;
  select secret into v_key from privacy.customer_pseudonym_secret;
  if v_key is null then raise exception 'PSEUDONYM_KEY_MISSING' using errcode = 'PT500'; end if;
  execute format('select encode(%I.hmac(convert_to($1, ''UTF8''), convert_to($2, ''UTF8''), ''sha256''), ''hex'')', v_schema)
     into v_hex using p_org_key::text || ':' || p_source_customer_id, v_key;
  return p_org_code || '-CUS-' || upper(left(v_hex, 10));
end $$;
revoke all on function reporting._customer_pseudonym(smallint, text, text) from public, anon, authenticated;

-- ---------------------------------------------------------------- 3. Top Customers
create function api.top_customers_v1(p_from date, p_to date, p_org_codes text[] default null, p_limit int default 10)
returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare
  v_role text; v_limit int; v_from int; v_to int; v_active_from int; v_today int;
  v_min_group constant int := 5;        -- aggregates and lists never describe a group of fewer than 5 customers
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

  create temp table if not exists pg_temp.tc_cust (
    org_key smallint, customer_key bigint, orders int, net numeric, last_key int, primary key (customer_key)) on commit drop;
  truncate pg_temp.tc_cust;

  -- Spending per identified customer in the period: completed sales on the order day, less refunds on the return day
  -- (only for organizations whose policy says they send returns), exactly as reporting.v_daily_financials counts them.
  insert into pg_temp.tc_cust
  with orgs as (
    select o.org_key, coalesce(p.sends_returns, true) as sends_returns
      from org.organization o left join reporting.financial_policy p on p.org_key = o.org_key
     where (p_org_codes is null or o.org_code = any (p_org_codes)) and app.can_see_org(o.org_key)),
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
                where date_key between v_from and v_to group by org_key) t on t.org_key = o.org_key
    left join (select org_key, sum(net) as net, count(*) filter (where orders > 0) as n from pg_temp.tc_cust group by org_key) c
           on c.org_key = o.org_key
   where (p_org_codes is null or o.org_code = any (p_org_codes)) and app.can_see_org(o.org_key)
     and o.registry_status <> 'pending';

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
           -- Executive: anonymized analytics. A rank instead of any identifier, no location, dates or status per row.
           coalesce(jsonb_agg(jsonb_build_object(
             'rank', k.rnk, 'label', 'Customer ' || k.rnk, 'org_code', o.org_code, 'org_name', o.org_name,
             'net_sales_php', round(k.net, 2), 'orders', k.orders,
             'avg_order_php', round(k.net / nullif(k.orders, 0), 2),
             'share_pct', case when tot.net > 0 then round(100 * k.net / tot.net, 2) end) order by k.rnk), '[]'::jsonb)
         else
           -- Super Admin: customer account monitoring under a pseudonym. Contact details are not held; purchase
           -- history (order lines, products) is restricted and not returned.
           coalesce(jsonb_agg(jsonb_build_object(
             'rank', k.rnk,
             'customer_id', reporting._customer_pseudonym(o.org_key, o.org_code, dc.source_customer_id),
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
                    join org.organization o on o.org_key = f.org_key
                   where f.date_key <= v_to and (p_org_codes is null or o.org_code = any (p_org_codes))
                     and app.can_see_org(o.org_key)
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
        'customer_id', 'hidden: ranks only', 'full_name', 'hidden', 'phone', 'hidden', 'email', 'hidden',
        'home_address', 'hidden', 'location', 'aggregated', 'date_registered', 'aggregated', 'account_status', 'aggregated',
        'purchase_history', 'anonymized analytics', 'total_spending', 'anonymized analytics', 'password', 'prohibited')
      else jsonb_build_object(
        'customer_id', 'pseudonymized', 'full_name', 'restricted: not held by OmniSpace', 'phone', 'restricted: not held by OmniSpace',
        'email', 'restricted: not held by OmniSpace', 'home_address', 'restricted: not held by OmniSpace',
        'location', 'allowed: city and province from orders', 'date_registered', 'allowed: first order date',
        'account_status', 'allowed: read from orders', 'purchase_history', 'restricted: not returned',
        'total_spending', 'pseudonymized', 'password', 'prohibited') end);
end $$;
revoke all on function api.top_customers_v1(date, date, text[], int) from public, anon;
grant execute on function api.top_customers_v1(date, date, text[], int) to authenticated;
comment on function api.top_customers_v1(date, date, text[], int) is
  'Top Customers by net sales after returns for a period. Executives get anonymized analytics (ranks, no identifiers); '
  'Super Admins get keyed pseudonyms, order-derived status and location, and lifetime totals (each call audited). '
  'Names, contacts, addresses and order lines are never returned; store accounts are refused.';

-- The dictionary row for the measure (data only; the KPI Dictionary page stays removed).
insert into reporting.metric_definition (metric_code, metric_name, definition, formula, unit, grain, source, time_basis,
  refresh, null_rule, additivity, better, owner)
values ('customer_net_sales', 'Customer spending',
        'Net sales after returns from one identified customer in the period.',
        'sum(completed line net sales on the order day) − sum(refunds on the return day, when the organization sends returns)',
        'PHP', 'customer × period', 'core.fact_sales_line, core.fact_returns', 'order day; return day for refunds',
        'after each warehouse load', 'Organizations that send no customer key have no identified customers; their sales stay under Unknown.',
        'additive', 'higher', 'Finance (to confirm)')
on conflict (metric_code) do nothing;

select audit.write_event('migration.top_customers_privacy', 'migration', '60', null, 'success', '{}'::jsonb, 'system');
