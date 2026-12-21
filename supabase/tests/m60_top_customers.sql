-- Migration 60 acceptance tests: Top Customers and the customer privacy rules by role. One transaction, ALWAYS rolled back.
--
-- Period 1 to 30 Nov 2026. Fictional customers (refs T60-…), worked out by hand:
--   PSG  C1: 2 orders 5,000 + 3,000 (Bacolod), refund 1,000 on 20 Nov -> 7,000; also 1,000 on 10 Jun 2025 (lifetime 3 / 8,000)
--        C2: 6,000 completed (Bacolod) + 9,999 cancelled -> 6,000, 1 order
--        C3 2,000, C4 1,500, C5 800 (all Bacolod), C7 300; C6: order 4,000 on 15 Oct, refund 500 on 10 Nov -> -500, 0 orders
--        C8: one order on 15 Jan 2026 only (inactive); Unknown member 10,000 in Nov
--        -> PSG net (financial layer) = 28,600 - 1,500 = 27,100; identified 17,600 - 500 = 17,100 (63.1%)
--   ZPU  Z1 9,000, Z2 100, Z3 100, Z4 9,500, Z5 9,600 (5 customers, listed)
--   KPOP K1 50,000, K2 40,000 (only 2 customers: never listed); a 5,000 refund for K1 is ignored (KPOP sends no returns)
-- Identified spending 17,600 + 28,300 + 90,000 = 135,900 over 13 customers (1 repeat); top 10 =
--   Z5 9,600, Z4 9,500, Z1 9,000, C1 7,000, C2 6,000, C3 2,000, C4 1,500, C5 800, C7 300, Z2 100 -> 45,800 (33.7%)
begin;

create temp table t_results (ok boolean, msg text);
create function pg_temp.chk(cond boolean, msg text) returns void language plpgsql as $$
begin insert into t_results values (coalesce(cond, false), msg); end $$;
create function pg_temp.run_as(p_uid uuid, stmt text) returns text language plpgsql as $$
declare v text;
begin
  perform set_config('request.jwt.claims',
    case when p_uid is null then '' else json_build_object('sub', p_uid, 'aal', 'aal1', 'role', 'authenticated')::text end, true);
  begin
    set local role authenticated;
    execute stmt into v;
  exception when others then v := 'ERR:' || sqlstate || ':' || sqlerrm;
  end;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return coalesce(v, '<null>');
end $$;

insert into auth.users (id, email) values ('eeeeeeee-0000-0000-0000-000000000001', 'admin@m60.test'),
  ('eeeeeeee-0000-0000-0000-000000000002', 'exec@m60.test'), ('eeeeeeee-0000-0000-0000-000000000003', 'store@m60.test'),
  ('eeeeeeee-0000-0000-0000-000000000004', 'off@m60.test');
update app.profiles set is_active = true, role = 'super_admin' where id = 'eeeeeeee-0000-0000-0000-000000000001';
update app.profiles set is_active = true, role = 'executive' where id = 'eeeeeeee-0000-0000-0000-000000000002';
update app.profiles set is_active = true, role = 'store_user', org_key = (select org_key from org.organization where org_code = 'PSG')
 where id = 'eeeeeeee-0000-0000-0000-000000000003';
update app.profiles set is_active = false, role = 'executive' where id = 'eeeeeeee-0000-0000-0000-000000000004';
create function pg_temp.o(c text) returns smallint language sql as $$ select org_key from org.organization where org_code = c $$;

insert into integration.sync_batch (org_key, source_system_key, entity, run_type, updated_since, updated_until)
  select o.org_key, s.source_system_key, 'order_lines', 'incremental', '2026-01-01', '2026-12-31'
  from org.organization o join org.source_system s using (org_key) where o.org_code = 'PSG';
create function pg_temp.b() returns uuid language sql as $$ select min(batch_id::text)::uuid from integration.sync_batch $$;

-- one sale line: (org, order id, customer ref or null, day, net amount, status, city or null)
create temp sequence s60;
create function pg_temp.sale(c text, ord text, ref text, day date, amt numeric, st text default 'Completed', city text default null)
returns void language sql as $$
  insert into core.fact_sales_line (org_key, source_order_id, source_order_line_id, line_no, order_ts, date_key, product_key,
    channel_key, customer_key, city_key, payment_method_key, status_key, quantity, unit_price, discount_amount, tax_amount,
    shipping_fee, unit_cost, cost_basis, discount_basis, currency_code, fx_rate_to_php, source_updated_at, batch_id)
  values (pg_temp.o(c), ord, ord || '-L' || nextval('s60'), 1, day::timestamptz, to_char(day, 'YYYYMMDD')::int,
    integration._product_key(pg_temp.o(c), 'T60-P', 'Test product'),
    (select channel_key from core.dim_channel where channel_type = 'Online'),
    integration._customer_key(pg_temp.o(c), ref, day),
    integration._city_key(case when city is null then null else 'Western Visayas' end,
                          case when city is null then null else 'Negros Occidental' end, city),
    (select min(payment_method_key) from core.dim_payment_method),
    (select status_key from core.dim_order_status where status_name = st),
    1, amt, 0, 0, 0, null, 'not_tracked', 'tracked', 'PHP', 1, now(), pg_temp.b()) $$;
create function pg_temp.refund(c text, ord text, day date, amt numeric) returns void language sql as $$
  insert into core.fact_returns (org_key, source_return_id, source_return_line_id, source_order_id, source_order_line_id,
    returned_at, date_key, product_key, channel_key, return_quantity, refund_amount, tax_refunded, currency_code, fx_rate_to_php,
    source_updated_at, batch_id)
  select org_key, 'R-' || ord, 'R-' || ord || '-1', source_order_id, source_order_line_id, day::timestamptz,
         to_char(day, 'YYYYMMDD')::int, product_key, channel_key, 1, amt, 0, 'PHP', 1, now(), pg_temp.b()
    from core.fact_sales_line where org_key = pg_temp.o(c) and source_order_id = ord $$;

select pg_temp.sale('PSG', 'P-C1-OLD', 'T60-C1', '2025-06-10', 1000, 'Completed', 'Bacolod City');
select pg_temp.sale('PSG', 'P-C1-A', 'T60-C1', '2026-11-03', 5000, 'Completed', 'Bacolod City');
select pg_temp.sale('PSG', 'P-C1-B', 'T60-C1', '2026-11-12', 3000, 'Completed', 'Bacolod City');
select pg_temp.refund('PSG', 'P-C1-A', '2026-11-20', 1000);
select pg_temp.sale('PSG', 'P-C2-A', 'T60-C2', '2026-11-05', 6000, 'Completed', 'Bacolod City');
select pg_temp.sale('PSG', 'P-C2-X', 'T60-C2', '2026-11-06', 9999, 'Cancelled', 'Bacolod City');
select pg_temp.sale('PSG', 'P-C3', 'T60-C3', '2026-11-07', 2000, 'Completed', 'Bacolod City');
select pg_temp.sale('PSG', 'P-C4', 'T60-C4', '2026-11-08', 1500, 'Completed', 'Bacolod City');
select pg_temp.sale('PSG', 'P-C5', 'T60-C5', '2026-11-09', 800, 'Completed', 'Bacolod City');
select pg_temp.sale('PSG', 'P-C6', 'T60-C6', '2026-10-15', 4000);
select pg_temp.refund('PSG', 'P-C6', '2026-11-10', 500);
select pg_temp.sale('PSG', 'P-C7', 'T60-C7', '2026-11-11', 300);
select pg_temp.sale('PSG', 'P-C8', 'T60-C8', '2026-01-15', 700);
select pg_temp.sale('PSG', 'P-U1', null, '2026-11-14', 10000);
select pg_temp.sale('ZPU', 'Z-1', 'T60-Z1', '2026-11-02', 9000);
select pg_temp.sale('ZPU', 'Z-2', 'T60-Z2', '2026-11-02', 100);
select pg_temp.sale('ZPU', 'Z-3', 'T60-Z3', '2026-11-02', 100);
select pg_temp.sale('ZPU', 'Z-4', 'T60-Z4', '2026-11-02', 9500);
select pg_temp.sale('ZPU', 'Z-5', 'T60-Z5', '2026-11-02', 9600);
select pg_temp.sale('KPOP', 'K-1', 'T60-K1', '2026-11-04', 50000);
select pg_temp.sale('KPOP', 'K-2', 'T60-K2', '2026-11-04', 40000);
select pg_temp.refund('KPOP', 'K-1', '2026-11-21', 5000);
-- daily summaries from the facts, as a sync would leave them
select reporting.rebuild(o.org_key, f, array(select distinct date_key from core.fact_sales_line where org_key = o.org_key
                                          union select distinct date_key from core.fact_returns where org_key = o.org_key))
  from org.organization o cross join unnest(array['sales','returns']) f where o.org_code in ('PSG','ZPU','KPOP');

create temp table r (name text primary key, v jsonb);
grant select on r to authenticated;
create function pg_temp.call(who text, args text) returns jsonb language plpgsql as $$
declare v text;
begin
  v := pg_temp.run_as(('eeeeeeee-0000-0000-0000-00000000000' || who)::uuid, 'select api.top_customers_v1(' || args || ')::text');
  if v like 'ERR:%' then return to_jsonb(v); end if;
  return v::jsonb;
end $$;
insert into r values ('exec', pg_temp.call('2', $$'2026-11-01', '2026-11-30'$$)),
                     ('admin', pg_temp.call('1', $$'2026-11-01', '2026-11-30'$$)),
                     ('admin2', pg_temp.call('1', $$'2026-11-01', '2026-11-30'$$)),
                     ('psg', pg_temp.call('1', $$'2026-11-01', '2026-11-30', array['PSG']$$)),
                     ('big', pg_temp.call('2', $$'2026-11-01', '2026-11-30', null, 500$$)),
                     ('store', pg_temp.call('3', $$'2026-11-01', '2026-11-30'$$)),
                     ('off', pg_temp.call('4', $$'2026-11-01', '2026-11-30'$$)),
                     ('bad', pg_temp.call('2', $$'2026-11-30', '2026-11-01'$$));
create function pg_temp.g(n text) returns jsonb language sql as $$ select v from r where name = n $$;
create function pg_temp.row1(n text, i int) returns jsonb language sql as $$ select (pg_temp.g(n) -> 'top') -> i $$;

-- ---------------------------------------------------------------- who may call
select pg_temp.chk(pg_temp.g('store') #>> '{}' like 'ERR:PT403%', 'store accounts are refused');
select pg_temp.chk(pg_temp.g('off') #>> '{}' like 'ERR:PT403%', 'inactive accounts are refused');
select pg_temp.chk(pg_temp.run_as(null, $$select api.top_customers_v1('2026-11-01', '2026-11-30')::text$$) like 'ERR:PT401%',
                   'signed-out callers are refused');
select pg_temp.chk(pg_temp.g('bad') #>> '{}' like 'ERR:PT400%', 'a backwards date range is refused');
select pg_temp.chk(pg_temp.run_as('eeeeeeee-0000-0000-0000-000000000001', 'select count(*)::text from privacy.customer_pseudonym_secret') like 'ERR:42501%',
                   'not even a Super Admin can read the pseudonym key');
select pg_temp.chk(pg_temp.run_as('eeeeeeee-0000-0000-0000-000000000001',
                   $$select reporting._customer_pseudonym(1::smallint, 'PSG', 'T60-C1')$$) like 'ERR:42501%',
                   'nobody signed in can compute a pseudonym from a guessed store code');
select pg_temp.chk((select count(*) = 1 from privacy.customer_pseudonym_secret where length(secret) >= 32), 'one pseudonym key exists');

-- ---------------------------------------------------------------- spending (same rule as the financial layer)
select pg_temp.chk(pg_temp.g('exec') ->> 'role' = 'executive' and pg_temp.g('admin') ->> 'role' = 'super_admin', 'the shape follows the caller''s role');
select pg_temp.chk((pg_temp.g('exec') #>> '{summary,customers}')::int = 13, '13 customers bought in the period (refund-only and inactive ones do not count)');
select pg_temp.chk((pg_temp.g('exec') #>> '{summary,repeat_customers}')::int = 1
               and (pg_temp.g('exec') #>> '{summary,repeat_rate_pct}')::numeric = 7.7, 'one repeat customer: 7.7%');
select pg_temp.chk((pg_temp.g('exec') #>> '{summary,identified_net_sales_php}')::numeric = 135900, 'identified spending 135,900');
select pg_temp.chk((pg_temp.g('exec') #>> '{summary,avg_spend_per_customer_php}')::numeric = 10453.85, 'average spend per customer 10,453.85');
select pg_temp.chk((pg_temp.g('exec') #>> '{summary,top_net_sales_php}')::numeric = 45800
               and (pg_temp.g('exec') #>> '{summary,top_share_pct}')::numeric = 33.7, 'the top 10 spent 45,800, 33.7% of identified spending');
select pg_temp.chk(jsonb_array_length(pg_temp.g('exec') -> 'top') = 10, 'ten rows by default');
select pg_temp.chk((pg_temp.row1('exec', 0) ->> 'net_sales_php')::numeric = 9600 and pg_temp.row1('exec', 0) ->> 'org_code' = 'ZPU',
                   'rank 1 is the 9,600 ZPU customer');
select pg_temp.chk((pg_temp.row1('exec', 3) ->> 'net_sales_php')::numeric = 7000 and (pg_temp.row1('exec', 3) ->> 'orders')::int = 2,
                   'refunds come off on the return day: 5,000 + 3,000 - 1,000 = 7,000 over 2 orders');
select pg_temp.chk((pg_temp.row1('exec', 4) ->> 'net_sales_php')::numeric = 6000 and (pg_temp.row1('exec', 4) ->> 'orders')::int = 1,
                   'cancelled orders do not count');
select pg_temp.chk(not exists (select 1 from jsonb_array_elements(pg_temp.g('exec') -> 'top') e where e ->> 'org_code' = 'KPOP'),
                   'an organization with fewer than 5 customers in the period is never listed, however large its buyers');
select pg_temp.chk((select (e ->> 'net_sales_php')::numeric from jsonb_array_elements(pg_temp.g('exec') -> 'organizations') e
                     where e ->> 'org_code' = 'KPOP') = 90000, 'KpopHAVEN sends no returns, so its refund is not taken off (policy)');
select pg_temp.chk((select (e ->> 'net_sales_php')::numeric = 27100 and (e ->> 'identified_net_sales_php')::numeric = 17100
                           and (e ->> 'identified_share_pct')::numeric = 63.1 and (e ->> 'customers')::int = 6
                      from jsonb_array_elements(pg_temp.g('exec') -> 'organizations') e where e ->> 'org_code' = 'PSG'),
                   'ProGear: 27,100 net sales, 17,100 (63.1%) from 6 identified customers');
select pg_temp.chk((select sum((e ->> 'net_sales_php')::numeric) from jsonb_array_elements(pg_temp.g('exec') -> 'organizations') e)
                 = (select sum(net_sales_php) from reporting.v_daily_financials where full_date between '2026-11-01' and '2026-11-30'),
                   'organization totals reconcile with the financial KPI layer');
select pg_temp.chk((pg_temp.g('big') ->> 'limit')::int = 50 and jsonb_array_length(pg_temp.g('big') -> 'top') = 11, 'the list is capped at 50 rows');
select pg_temp.chk(jsonb_array_length(pg_temp.g('psg') -> 'top') = 6
               and not exists (select 1 from jsonb_array_elements(pg_temp.g('psg') -> 'top') e where e ->> 'org_code' <> 'PSG'),
                   'the organization filter keeps only ProGear''s customers');

-- ---------------------------------------------------------------- Executive: anonymized analytics
select pg_temp.chk(pg_temp.row1('exec', 0) ->> 'label' = 'Customer 1' and (pg_temp.row1('exec', 0) ->> 'rank')::int = 1, 'Executives see ranks, not identifiers');
select pg_temp.chk(not exists (select 1 from jsonb_array_elements(pg_temp.g('exec') -> 'top') e
                                where e ?| array['customer_id','location','first_order_date','last_order_date','account_status',
                                                 'lifetime_net_sales_php','full_name','phone','email','home_address']),
                   'Executive rows carry no identifier, location, dates, status or lifetime totals');
select pg_temp.chk(pg_temp.g('exec')::text not like '%T60-%' and pg_temp.g('exec')::text not like '%-CUS-%',
                   'no store customer code and no pseudonym reaches an Executive');
select pg_temp.chk(pg_temp.g('exec') #>> '{privacy,total_spending}' = 'anonymized analytics', 'the response states the Executive rules');
select pg_temp.chk((select count(*) from audit.audit_log a join r on true where r.name = 'exec' and a.action = 'customer.top_customers_viewed'
                     and a.actor_id = 'eeeeeeee-0000-0000-0000-000000000002') = 0, 'Executive analytics are not logged as customer-record access');

-- ---------------------------------------------------------------- aggregates and small groups
select pg_temp.chk((select (e ->> 'customers')::int = 5 and (e ->> 'net_sales_php')::numeric = 41100
                      from jsonb_array_elements(pg_temp.g('exec') -> 'spend_bands') e where e ->> 'band' = '₱5,000 to ₱19,999'),
                   'spending band of 5 customers is shown (41,100)');
select pg_temp.chk((select e ->> 'customers' is null and (e ->> 'suppressed')::boolean and e ->> 'net_sales_php' is null
                      from jsonb_array_elements(pg_temp.g('exec') -> 'spend_bands') e where e ->> 'band' = 'Under ₱1,000'),
                   'a band of 4 customers shows no count or amount');
select pg_temp.chk((select (e ->> 'customers')::int = 0 and not (e ->> 'suppressed')::boolean
                      from jsonb_array_elements(pg_temp.g('exec') -> 'spend_bands') e where e ->> 'band' = '₱100,000 or more'),
                   'an empty band shows zero');
select pg_temp.chk((select (e ->> 'customers')::int from jsonb_array_elements(pg_temp.g('exec') -> 'first_order_years') e
                     where (e ->> 'first_order_year')::int = 2026) = 12
               and (select e ->> 'customers' is null from jsonb_array_elements(pg_temp.g('exec') -> 'first_order_years') e
                     where (e ->> 'first_order_year')::int = 2025), 'first-order years: 12 in 2026, the single 2025 customer hidden');
select pg_temp.chk((pg_temp.g('exec') #>> '{activity,active}')::int = 14 and pg_temp.g('exec') #>> '{activity,inactive}' is null,
                   'activity: 14 active, 1 inactive hidden as fewer than 5');
select pg_temp.chk(jsonb_array_length(pg_temp.g('exec') -> 'places') = 1
               and pg_temp.g('exec') #>> '{places,0,city}' = 'Bacolod City' and (pg_temp.g('exec') #>> '{places,0,customers}')::int = 5,
                   'places: Bacolod City with 5 customers; places with fewer are left out');

-- ---------------------------------------------------------------- Super Admin: pseudonymized account monitoring
select pg_temp.chk((select bool_and(e ->> 'customer_id' ~ ('^' || (e ->> 'org_code') || '-CUS-[0-9A-F]{10}$'))
                      from jsonb_array_elements(pg_temp.g('admin') -> 'top') e), 'Super Admins see pseudonyms like ZPU-CUS-1A2B3C4D5E');
select pg_temp.chk(pg_temp.g('admin')::text not like '%T60-%', 'the store''s own customer code never leaves the database');
select pg_temp.chk((select count(distinct e ->> 'customer_id') = 10 from jsonb_array_elements(pg_temp.g('admin') -> 'top') e),
                   'pseudonyms are distinct');
select pg_temp.chk(pg_temp.g('admin') -> 'top' = pg_temp.g('admin2') -> 'top', 'pseudonyms are stable between calls');
select pg_temp.chk(pg_temp.row1('admin', 3) ->> 'customer_id' <>
                   'C-' || left(md5('PSG:T60-C1'), 8), 'the pseudonym is keyed, not a plain hash of the store code');
select pg_temp.chk((pg_temp.row1('admin', 3) ->> 'lifetime_orders')::int = 3 and (pg_temp.row1('admin', 3) ->> 'lifetime_net_sales_php')::numeric = 8000
               and pg_temp.row1('admin', 3) ->> 'first_order_date' = '2025-06-10' and pg_temp.row1('admin', 3) ->> 'last_order_date' = '2026-11-12',
                   'lifetime: 3 orders, 8,000 after the refund; first order 10 Jun 2025, last 12 Nov 2026');
select pg_temp.chk(pg_temp.row1('admin', 3) ->> 'account_status' = 'Active' and pg_temp.row1('admin', 3) ->> 'location' = 'Bacolod City, Negros Occidental',
                   'status is read from orders and the location from the order city');
select pg_temp.chk(pg_temp.row1('admin', 0) -> 'location' = 'null'::jsonb, 'no city sent: location is empty, never guessed');
select pg_temp.chk(not exists (select 1 from jsonb_array_elements(pg_temp.g('admin') -> 'top') e
                                where e ?| array['full_name','phone','email','home_address','password','lines','products']),
                   'no name, contact, address, password or purchase lines are returned to a Super Admin');
select pg_temp.chk(pg_temp.g('admin') #>> '{privacy,purchase_history}' = 'restricted: not returned'
               and pg_temp.g('admin') #>> '{privacy,email}' like 'restricted%', 'the response states the Super Admin rules');
select pg_temp.chk((select count(*) from audit.audit_log where action = 'customer.top_customers_viewed'
                     and actor_id = 'eeeeeeee-0000-0000-0000-000000000001') = 3
               and (select details ->> 'rows' from audit.audit_log where action = 'customer.top_customers_viewed'
                     and actor_id = 'eeeeeeee-0000-0000-0000-000000000001' order by id limit 1) = '10',
                   'every Super Admin view is audited (period, organizations, row count; no identifiers)');
select pg_temp.chk((select bool_and(details::text not like '%-CUS-%') from audit.audit_log where action = 'customer.top_customers_viewed'),
                   'the audit trail holds no pseudonyms');

do $$
declare p int; f int; fl text;
begin
  select count(*) filter (where ok), count(*) filter (where not ok), coalesce(string_agg(msg, ' | ') filter (where not ok), 'none') into p, f, fl from t_results;
  if f > 0 then raise exception 'M60 TESTS FAILED: % passed, % failed: %', p, f, fl; end if;
  raise notice 'PASS  M60 acceptance checks: % passed, 0 failed', p;
end $$;
rollback;
