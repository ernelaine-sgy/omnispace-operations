-- Migration 62 acceptance tests: masked customer names in Top Customers. One transaction, ALWAYS rolled back.
-- Fictional KPOP customers T62-A..F loaded through integration.load_page (the path a store's order lines take), each
-- with one completed line in Dec 2026: A 6,000 "A**** B*****", B 5,000 "C**** D*", C 4,000 "E******** S*",
-- D 3,000 "F*** G****", E 2,000 (sends an unmasked name, which is ignored), F 1,000 (sends no name).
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

insert into auth.users (id, email) values ('eeeeeeee-0000-0000-0000-000000000621', 'admin@m62.test'),
  ('eeeeeeee-0000-0000-0000-000000000622', 'exec@m62.test'), ('eeeeeeee-0000-0000-0000-000000000623', 'store@m62.test');
update app.profiles set is_active = true, role = 'super_admin' where id = 'eeeeeeee-0000-0000-0000-000000000621';
update app.profiles set is_active = true, role = 'executive' where id = 'eeeeeeee-0000-0000-0000-000000000622';
update app.profiles set is_active = true, role = 'store_user', org_key = (select org_key from org.organization where org_code = 'KPOP')
 where id = 'eeeeeeee-0000-0000-0000-000000000623';

create temp table s (name text primary key, val uuid);
insert into s select 'p', integration.open_batch(o.org_key, ss.source_system_key, 'products', 'backfill', '2023-01-01', null, '2026-12-31')
  from org.organization o join org.source_system ss using (org_key) where o.org_code = 'KPOP';
select integration.load_page((select val from s where name = 'p'), jsonb_build_object('entity', 'products', 'contract_version', '1.3', 'count', 1,
  'data', jsonb_build_array(jsonb_build_object('source_product_id', 'T62-P', 'product_name', 'Photocard set', 'list_price', '1000.00',
    'unit_cost', null, 'cost_basis', 'not_tracked', 'is_active', true, 'source_updated_at', '2026-12-01T00:00:00.000Z'))));
create function pg_temp.line(id text, ref text, amt text, ts text, extra jsonb default '{}') returns jsonb language sql as $$
  select jsonb_build_object('source_order_id', id, 'source_order_line_id', id, 'line_no', 1, 'order_ts', ts,
    'order_status', 'Completed', 'source_status', 'completed', 'source_product_id', 'T62-P', 'quantity', 1, 'unit_price', amt,
    'discount_amount', '0.00', 'tax_amount', '0.00', 'shipping_fee', '0.00', 'unit_cost', null, 'cost_basis', 'not_tracked',
    'discount_basis', 'tracked', 'product_identity', 'known', 'currency_code', 'PHP', 'channel_type', 'Online',
    'payment_method', 'GCash', 'customer_ref', ref, 'is_deleted', false, 'source_updated_at', ts) || extra $$;
insert into s select 'b', integration.open_batch(o.org_key, ss.source_system_key, 'order_lines', 'backfill', '2023-01-01', null, '2026-12-31')
  from org.organization o join org.source_system ss using (org_key) where o.org_code = 'KPOP';
create function pg_temp.page(lines jsonb) returns jsonb language sql as $$
  select integration.load_page((select val from s where name = 'b'), jsonb_build_object('entity', 'order_lines',
    'contract_version', '1.3', 'count', jsonb_array_length(lines), 'data', lines)) $$;
create function pg_temp.nm(ref text) returns text language sql as $$
  select coalesce(display_name_masked, '(none)') from core.dim_customer c join org.organization o using (org_key)
   where o.org_code = 'KPOP' and source_customer_id = ref $$;

create temp table r (name text primary key, v jsonb);
grant select on r to authenticated;
insert into r values ('load1', pg_temp.page(jsonb_build_array(
  pg_temp.line('T62-1', 'T62-A', '6000.00', '2026-12-02T02:00:00.000Z', '{"customer_name_masked": "A**** B*****"}'),
  pg_temp.line('T62-2', 'T62-B', '5000.00', '2026-12-03T02:00:00.000Z', '{"customer_name_masked": "C**** D*"}'),
  pg_temp.line('T62-3', 'T62-C', '4000.00', '2026-12-04T02:00:00.000Z', '{"customer_name_masked": "E******** S*"}'),
  pg_temp.line('T62-4', 'T62-D', '3000.00', '2026-12-05T02:00:00.000Z', '{"customer_name_masked": "F*** G****"}'),
  pg_temp.line('T62-5', 'T62-E', '2000.00', '2026-12-06T02:00:00.000Z', '{"customer_name_masked": "Ernelaine Sy"}'),
  pg_temp.line('T62-6', 'T62-F', '1000.00', '2026-12-07T02:00:00.000Z'),
  pg_temp.line('T62-7', null, '500.00', '2026-12-08T02:00:00.000Z', '{"customer_name_masked": "U****"}'))));

-- ---------------------------------------------------------------- storing the masked name
select pg_temp.chk((select (v ->> 'loaded')::int = 7 from r where name = 'load1'), 'all 7 lines load (a name never blocks a sale)');
select pg_temp.chk(pg_temp.nm('T62-A') = 'A**** B*****' and pg_temp.nm('T62-C') = 'E******** S*', 'a masked name is stored on its customer');
select pg_temp.chk(pg_temp.nm('T62-E') = '(none)', 'a name that is not masked is not stored');
select pg_temp.chk(not exists (select 1 from core.dim_customer where display_name_masked ~* 'ernelaine'), 'the unmasked name is nowhere in the customer table');
select pg_temp.chk(pg_temp.nm('T62-F') = '(none)', 'a customer whose store sends no name has none');
select pg_temp.chk(pg_temp.nm('__UNKNOWN__') = '(none)', 'a name on a line with no customer never lands on the Unknown member');
insert into r values ('load2', pg_temp.page(jsonb_build_array(
  pg_temp.line('T62-1b', 'T62-A', '100.00', '2026-12-09T02:00:00.000Z'),
  pg_temp.line('T62-2b', 'T62-B', '100.00', '2026-12-09T02:00:00.000Z', '{"customer_name_masked": null}'),
  pg_temp.line('T62-3b', 'T62-C', '100.00', '2026-12-09T02:00:00.000Z', '{"customer_name_masked": "E******** T*****"}'))));
select pg_temp.chk(pg_temp.nm('T62-A') = 'A**** B*****', 'a later line without the key leaves the stored name');
select pg_temp.chk(pg_temp.nm('T62-B') = '(none)', 'a later line with an empty name clears it (the store removed the name)');
select pg_temp.chk(pg_temp.nm('T62-C') = 'E******** T*****', 'a later line with a new masked name updates it');
update core.dim_customer set display_name_masked = 'C**** D*' where source_customer_id = 'T62-B';
do $$ begin
  update core.dim_customer set display_name_masked = 'Ernelaine Sy' where source_customer_id = 'T62-E';
  insert into t_results values (false, 'the column refuses a real name');
exception when check_violation then insert into t_results values (true, 'the column refuses a real name');
end $$;
do $$ begin
  update core.dim_customer set display_name_masked = 'E* S* T* U* V* W*' where source_customer_id = 'T62-E';
  insert into t_results values (false, 'the column refuses more than five words');
exception when check_violation then insert into t_results values (true, 'the column refuses more than five words');
end $$;
do $$ begin
  update core.dim_customer set display_name_masked = 'U****' where is_unknown_member
     and org_key = (select org_key from org.organization where org_code = 'KPOP');
  insert into t_results values (false, 'the Unknown member can never carry a name');
exception when check_violation then insert into t_results values (true, 'the Unknown member can never carry a name');
end $$;
select pg_temp.chk((select count(*) = 0 from pg_proc p where p.oid in ('integration._apply(text,smallint,uuid,jsonb)'::regprocedure,
                     'integration._apply_base(text,smallint,uuid,jsonb)'::regprocedure)
                     and (has_function_privilege('authenticated', p.oid, 'EXECUTE') or has_function_privilege('anon', p.oid, 'EXECUTE'))),
                   'neither loader function is callable by anon or authenticated');

-- ---------------------------------------------------------------- what each role sees
create function pg_temp.call(who text) returns jsonb language plpgsql as $$
declare v text;
begin
  v := pg_temp.run_as(('eeeeeeee-0000-0000-0000-00000000062' || who)::uuid,
                      $q$select api.top_customers_v1('2026-12-01', '2026-12-31', array['KPOP'])::text$q$);
  if v like 'ERR:%' then return to_jsonb(v); end if;
  return v::jsonb;
end $$;
insert into r values ('exec', pg_temp.call('2')), ('admin', pg_temp.call('1')), ('store', pg_temp.call('3'));
create function pg_temp.g(n text) returns jsonb language sql as $$ select v from r where name = n $$;
create function pg_temp.rw(n text, i int) returns jsonb language sql as $$ select v -> 'top' -> i from r where name = n $$;
select pg_temp.chk(jsonb_array_length(pg_temp.g('exec') -> 'top') = 6, 'KPOP''s 6 identified customers are listed');
select pg_temp.chk(pg_temp.rw('exec', 0) ->> 'label' = 'A**** B*****' and pg_temp.rw('exec', 0) ->> 'name' = 'A**** B*****',
                   'Executives see the masked name in place of "Customer 1"');
select pg_temp.chk(pg_temp.rw('exec', 2) ->> 'label' = 'E******** T*****', 'the newest masked name is shown');
select pg_temp.chk(pg_temp.rw('exec', 4) ->> 'label' = 'Customer 5' and pg_temp.rw('exec', 4) -> 'name' = 'null'::jsonb
               and pg_temp.rw('exec', 5) ->> 'label' = 'Customer 6', 'with no masked name the label stays "Customer N"');
select pg_temp.chk(not exists (select 1 from jsonb_array_elements(pg_temp.g('exec') -> 'top') e
                                where e ?| array['customer_id','location','first_order_date','account_status','full_name','phone','email']),
                   'Executive rows still carry no identifier, location, dates or contact details');
select pg_temp.chk((select bool_and((select array_agg(k) from jsonb_object_keys(e) k)
                      <@ array['avg_order_php','label','name','net_sales_php','org_code','org_name','orders','rank','share_pct'])
                      from jsonb_array_elements(pg_temp.g('exec') -> 'top') e), 'an Executive row holds exactly rank, label, name, organization and spending figures');
select pg_temp.chk(pg_temp.g('exec')::text not like '%T62-%' and pg_temp.g('exec')::text not like '%-CUS-%',
                   'no store customer code and no pseudonym reaches an Executive');
select pg_temp.chk(pg_temp.rw('admin', 0) ->> 'name' = 'A**** B*****'
               and pg_temp.rw('admin', 0) ->> 'customer_id' ~ '^KPOP-CUS-[0-9A-F]{10}$', 'Super Admins see the pseudonym and the masked name');
select pg_temp.chk(pg_temp.rw('admin', 5) -> 'name' = 'null'::jsonb, 'Super Admins see no name when the store sent none');
select pg_temp.chk(pg_temp.g('admin')::text not like '%T62-%', 'the store''s own customer code never leaves the database');
select pg_temp.chk((select bool_and(r.v::text !~* 'ernelaine') from r), 'the unmasked name never reaches anyone');
select pg_temp.chk(pg_temp.g('exec') #>> '{privacy,full_name}' = 'masked: first letter of each word'
               and pg_temp.g('admin') #>> '{privacy,full_name}' = 'masked: first letter of each word'
               and pg_temp.g('admin') #>> '{privacy,email}' like 'restricted%', 'the response states the name rule for both roles');
select pg_temp.chk(pg_temp.g('store') #>> '{}' like 'ERR:PT403%', 'store accounts are still refused');

do $$
declare p int; f int; fl text;
begin
  select count(*) filter (where ok), count(*) filter (where not ok), coalesce(string_agg(msg, ' | ') filter (where not ok), 'none') into p, f, fl from t_results;
  if f > 0 then raise exception 'M62 TESTS FAILED: % passed, % failed: %', p, f, fl; end if;
  raise notice 'PASS  M62 acceptance checks: % passed, 0 failed', p;
end $$;
rollback;
