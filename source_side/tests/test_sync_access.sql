-- Tests for 030_omnispace_sync_access.sql. Run against a database that already has the
-- organization schema + 010 + 020 + seed (built by the baseline run_all.sh) and 030 applied.
-- psql variables: :org (kpop|progear) — selects the store-specific direct-read checks.
-- Every check prints PASS/FAIL; the last line is SYNC_ACCESS_RESULT <passed>/<failed>.
-- Requests are simulated the way the Supabase Data API runs them: SET ROLE to the JWT role
-- and request.jwt.claims set to the token's claims; auth.uid() reads the sub claim.
\set ON_ERROR_STOP 1
set client_min_messages = warning;

-- auth.uid() exactly as Supabase defines it (reads both the old and new claim settings)
create or replace function auth.uid() returns uuid language sql stable as $f$
  select coalesce(nullif(current_setting('request.jwt.claim.sub', true), ''),
                  (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub'))::uuid
$f$;

drop table if exists pg_temp.results;
create temp table results (n serial, name text, ok boolean, detail text);
grant all on results to public;
grant usage, select on sequence results_n_seq to public;

-- chk(name, sql, expected) — runs sql as the CURRENT role; expected is
--   'ok' (no error) | 'err:<sqlstate>' | 'eq:<text>' (first column of first row as text)
create or replace function pg_temp.chk(p_name text, p_sql text, p_expect text) returns void
language plpgsql as $$
declare v text; v_state text; v_msg text;
begin
  begin
    execute p_sql into v;
    if p_expect = 'ok' then
      insert into results(name, ok, detail) values (p_name, true, null);
    elsif p_expect like 'eq:%' then
      insert into results(name, ok, detail) values (p_name, v is not distinct from substr(p_expect, 4),
        'got ' || coalesce(v, 'NULL'));
    else
      insert into results(name, ok, detail) values (p_name, false, 'no error; got ' || coalesce(v, 'NULL'));
    end if;
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate, v_msg = message_text;
    insert into results(name, ok, detail) values (p_name, p_expect = 'err:' || v_state, v_state || ' ' || v_msg);
  end;
end $$;
grant execute on function pg_temp.chk(text, text, text) to public;

-- users: the sync user, a second ordinary signed-up user, a soon-to-be-revoked sync user
insert into auth.users (id, email) values
  ('0a5c5e11-5f1c-4d0e-9b7a-0000000005c1', 'omnispace-sync@test.invalid'),
  ('0a5c5e11-5f1c-4d0e-9b7a-0000000005c2', 'someone@test.invalid'),
  ('0a5c5e11-5f1c-4d0e-9b7a-0000000005c3', 'old-sync@test.invalid');
insert into omnispace_sync.allowed_user (user_id, note) values
  ('0a5c5e11-5f1c-4d0e-9b7a-0000000005c1', 'test sync'),
  ('0a5c5e11-5f1c-4d0e-9b7a-0000000005c3', 'test old sync');

-- reference answers, computed as the owner
create temp table ref as select
  omnispace_api.meta()::text as meta,
  (omnispace_api.get_page('order_lines', '2000-01-01T00:00:00.000Z', null, '2100-01-01T00:00:00.000Z', 3) - 'generated_at')::text as p1,
  (omnispace_api.get_page('products',    '2000-01-01T00:00:00.000Z', null, '2100-01-01T00:00:00.000Z', 1000) - 'generated_at')::text as prod;
-- generated_at is the time the page was built, so it is left out of every comparison
grant select on ref to public;

-- ---------- fixture checks (as owner) ----------
-- The "sync user sees 0 rows" checks below only mean something if the owner sees rows in the
-- same tables. If any of these fail, the fixture is empty and every zero-row check is void.
\if :is_kpop
select pg_temp.chk('fixture: KPOP orders has rows (owner)',      $q$ select (count(*) > 0)::text from public.orders $q$, 'eq:true');
select pg_temp.chk('fixture: KPOP order_items has rows (owner)', $q$ select (count(*) > 0)::text from public.order_items $q$, 'eq:true');
select pg_temp.chk('fixture: KPOP customers has rows (owner)',   $q$ select (count(*) > 0)::text from public.customers $q$, 'eq:true');
select pg_temp.chk('fixture: KPOP products has rows (owner)',    $q$ select (count(*) > 0)::text from public.products $q$, 'eq:true');
select pg_temp.chk('fixture: KPOP inventory has rows (owner)',   $q$ select (count(*) > 0)::text from public.inventory $q$, 'eq:true');
\else
select pg_temp.chk('fixture: ProGear sales has rows (owner)',      $q$ select (count(*) > 0)::text from public.sales $q$, 'eq:true');
select pg_temp.chk('fixture: ProGear sale_items has rows (owner)', $q$ select (count(*) > 0)::text from public.sale_items $q$, 'eq:true');
select pg_temp.chk('fixture: ProGear customers has rows (owner)',  $q$ select (count(*) > 0)::text from public.customers $q$, 'eq:true');
select pg_temp.chk('fixture: ProGear returns has rows (owner)',    $q$ select (count(*) > 0)::text from public.returns $q$, 'eq:true');
select pg_temp.chk('fixture: ProGear products has rows (owner)',   $q$ select (count(*) > 0)::text from public.products $q$, 'eq:true');
\endif

-- ---------- static checks (as owner) ----------
select pg_temp.chk('anon cannot execute get_page',
  $q$ select has_function_privilege('anon', 'omnispace_sync.get_page(text,text,text,text,integer)', 'execute')::text $q$, 'eq:false');
select pg_temp.chk('anon cannot execute meta',
  $q$ select has_function_privilege('anon', 'omnispace_sync.meta()', 'execute')::text $q$, 'eq:false');
select pg_temp.chk('anon has no usage on omnispace_sync',
  $q$ select has_schema_privilege('anon', 'omnispace_sync', 'usage')::text $q$, 'eq:false');
select pg_temp.chk('PUBLIC cannot execute get_page',
  $q$ select coalesce(bool_or(a.grantee = 0), false)::text from pg_proc p, aclexplode(p.proacl) a
      where p.oid = 'omnispace_sync.get_page(text,text,text,text,integer)'::regprocedure and a.privilege_type = 'EXECUTE' $q$, 'eq:false');
select pg_temp.chk('authenticated cannot execute the gate directly',
  $q$ select has_function_privilege('authenticated', 'omnispace_sync.assert_sync_user()', 'execute')::text $q$, 'eq:false');
select pg_temp.chk('authenticated still cannot execute omnispace_api.get_page',
  $q$ select has_function_privilege('authenticated', 'omnispace_api.get_page(text,text,text,text,integer)', 'execute')::text $q$, 'eq:false');
select pg_temp.chk('authenticated has no usage on omnispace_api',
  $q$ select has_schema_privilege('authenticated', 'omnispace_api', 'usage')::text $q$, 'eq:false');
select pg_temp.chk('all omnispace_sync functions are security definer with empty search_path',
  $q$ select (count(*) = 3 and count(*) filter (where p.prosecdef
                 and p.proconfig is not distinct from array['search_path=""']) = 3)::text
      from pg_proc p where p.pronamespace = 'omnispace_sync'::regnamespace $q$, 'eq:true');
select pg_temp.chk('allowed_user has RLS enabled and no policies',
  $q$ select (c.relrowsecurity and not exists (select 1 from pg_policy where polrelid = c.oid))::text
      from pg_class c where c.oid = 'omnispace_sync.allowed_user'::regclass $q$, 'eq:true');
select pg_temp.chk('omnispace_reader grants unchanged',
  $q$ select (has_function_privilege('omnispace_reader', 'omnispace_api.get_page(text,text,text,text,integer)', 'execute')
          and has_function_privilege('omnispace_reader', 'omnispace_api.meta()', 'execute'))::text $q$, 'eq:true');

-- ---------- the sync user, as the Data API would run it ----------
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"0a5c5e11-5f1c-4d0e-9b7a-0000000005c1","role":"authenticated"}', false);

select pg_temp.chk('sync: meta() equals the adapter''s meta()',
  $q$ select (omnispace_sync.meta()::text = (select meta from ref))::text $q$, 'eq:true');
select pg_temp.chk('sync: get_page with named arguments (as the Data API sends JSON) equals the adapter',
  $q$ select ((omnispace_sync.get_page(entity => 'order_lines', updated_since => '2000-01-01T00:00:00.000Z',
        after_key => null, updated_until => '2100-01-01T00:00:00.000Z', "limit" => 3) - 'generated_at')::text = (select p1 from ref))::text $q$, 'eq:true');
select pg_temp.chk('sync: products page equals the adapter',
  $q$ select ((omnispace_sync.get_page(entity => 'products', updated_since => '2000-01-01T00:00:00.000Z',
        updated_until => '2100-01-01T00:00:00.000Z', "limit" => 1000) - 'generated_at')::text = (select prod from ref))::text $q$, 'eq:true');
select pg_temp.chk('sync: limit defaults to 500 when omitted',
  $q$ select ((omnispace_sync.get_page(entity => 'products', updated_since => '2000-01-01T00:00:00.000Z',
        updated_until => '2100-01-01T00:00:00.000Z') - 'generated_at')::text
      = (select (omnispace_sync.get_page('products', '2000-01-01T00:00:00.000Z', null, '2100-01-01T00:00:00.000Z', 500) - 'generated_at')::text))::text $q$, 'eq:true');
select pg_temp.chk('sync: next cursor continues the walk',
  $q$ select (omnispace_sync.get_page('order_lines', (p->'next'->>'updated_at'),
                 (p->'next'->>'key'), '2100-01-01T00:00:00.000Z', 3)->'data'->0 <> (p->'data'->0))::text
      from (select (select p1 from ref)::jsonb as p) s where s.p->'next' is not null and s.p->'next' <> 'null'::jsonb $q$, 'eq:true');
select pg_temp.chk('sync: adapter validation errors still reach the caller (limit 0)',
  $q$ select omnispace_sync.get_page('products', '2000-01-01T00:00:00.000Z', null, null, 0)::text $q$, 'err:PT400');
select pg_temp.chk('sync: cannot call omnispace_api.get_page directly',
  $q$ select omnispace_api.get_page('products', '2000-01-01T00:00:00.000Z')::text $q$, 'err:42501');
select pg_temp.chk('sync: cannot read omnispace_api.config',
  $q$ select count(*)::text from omnispace_api.config $q$, 'err:42501');
select pg_temp.chk('sync: cannot call the gate directly',
  $q$ select omnispace_sync.assert_sync_user()::text $q$, 'err:42501');
select pg_temp.chk('sync: cannot read the allow-list',
  $q$ select count(*)::text from omnispace_sync.allowed_user $q$, 'err:42501');
select pg_temp.chk('sync: cannot add a user to the allow-list',
  $q$ insert into omnispace_sync.allowed_user (user_id) values ('0a5c5e11-5f1c-4d0e-9b7a-0000000005c2') returning 'x' $q$, 'err:42501');
-- the sync user gets nothing from the store's own tables (it has no staff/admin/customer record)
\if :is_kpop
select pg_temp.chk('sync: KPOP orders not readable directly (0 rows under store RLS)',
  $q$ select count(*)::text from public.orders $q$, 'eq:0');
select pg_temp.chk('sync: KPOP order_items not readable directly',
  $q$ select count(*)::text from public.order_items $q$, 'eq:0');
select pg_temp.chk('sync: KPOP customers not readable directly',
  $q$ select count(*)::text from public.customers $q$, 'eq:0');
select pg_temp.chk('sync: KPOP products not readable directly',
  $q$ select count(*)::text from public.products $q$, 'eq:0');
select pg_temp.chk('sync: KPOP inventory not readable directly',
  $q$ select count(*)::text from public.inventory $q$, 'eq:0');
select pg_temp.chk('sync: KPOP create_order refused (no write path)',
  $q$ select public.create_order(null, 'Silay', 'Pending', '[{"product_id":1,"quantity":1}]'::jsonb) $q$, 'err:P0001');
\else
select pg_temp.chk('sync: ProGear sales not readable directly (0 rows under store RLS)',
  $q$ select count(*)::text from public.sales $q$, 'eq:0');
select pg_temp.chk('sync: ProGear sale_items not readable directly',
  $q$ select count(*)::text from public.sale_items $q$, 'eq:0');
select pg_temp.chk('sync: ProGear customers not readable directly',
  $q$ select count(*)::text from public.customers $q$, 'eq:0');
select pg_temp.chk('sync: ProGear returns not readable directly',
  $q$ select count(*)::text from public.returns $q$, 'eq:0');
-- KNOWN AND EXPECTED, not caused by 030: ProGear's own RLS lets anon AND authenticated read nine
-- catalog tables. The sync user is an authenticated user, so it can read them directly through
-- ProGear's public API, without the gateway. These checks record that fact; the anon section
-- below checks the sync user sees exactly what anon sees there (no more).
select pg_temp.chk('sync: ProGear public catalog IS readable directly (pre-existing public policy)',
  $q$ select (count(*) > 0)::text from public.products $q$, 'eq:true');
select string_agg(t || '=' || n, ',' order by t) as sync_catalog from (
  select 'activities' t, count(*) n from public.activities union all
  select 'activity_classification_map', count(*) from public.activity_classification_map union all
  select 'activity_classifications', count(*) from public.activity_classifications union all
  select 'brands', count(*) from public.brands union all
  select 'departments', count(*) from public.departments union all
  select 'product_activities', count(*) from public.product_activities union all
  select 'product_audiences', count(*) from public.product_audiences union all
  select 'product_variants', count(*) from public.product_variants union all
  select 'products', count(*) from public.products) c \gset
\endif

-- ---------- an ordinary signed-up user ----------
select set_config('request.jwt.claims', '{"sub":"0a5c5e11-5f1c-4d0e-9b7a-0000000005c2","role":"authenticated"}', false);
select pg_temp.chk('other user: get_page denied',
  $q$ select omnispace_sync.get_page('products', '2000-01-01T00:00:00.000Z')::text $q$, 'err:42501');
select pg_temp.chk('other user: meta denied',
  $q$ select omnispace_sync.meta()::text $q$, 'err:42501');

-- ---------- authenticated role but no user in the token ----------
select set_config('request.jwt.claims', '{"role":"authenticated"}', false);
select pg_temp.chk('no sub claim: get_page denied',
  $q$ select omnispace_sync.get_page('products', '2000-01-01T00:00:00.000Z')::text $q$, 'err:42501');
select set_config('request.jwt.claims', '', false);
select pg_temp.chk('no claims at all: meta denied',
  $q$ select omnispace_sync.meta()::text $q$, 'err:42501');
select pg_temp.chk('forged sub that is not an auth user: denied',
  $q$ select set_config('request.jwt.claims', '{"sub":"0a5c5e11-5f1c-4d0e-9b7a-0000000005c4","role":"authenticated"}', false) || omnispace_sync.meta()::text $q$, 'err:42501');
reset role;

-- ---------- anon (publishable key, nobody signed in) ----------
set role anon;
select set_config('request.jwt.claims', '{"role":"anon"}', false);
select pg_temp.chk('anon: get_page denied',
  $q$ select omnispace_sync.get_page('products', '2000-01-01T00:00:00.000Z')::text $q$, 'err:42501');
select pg_temp.chk('anon: meta denied',
  $q$ select omnispace_sync.meta()::text $q$, 'err:42501');
\if :is_kpop
\else
select pg_temp.chk('anon sees exactly the same nine ProGear catalog tables as the sync user (no more for sync)',
  $q$ select string_agg(t || '=' || n, ',' order by t) from (
    select 'activities' t, count(*) n from public.activities union all
    select 'activity_classification_map', count(*) from public.activity_classification_map union all
    select 'activity_classifications', count(*) from public.activity_classifications union all
    select 'brands', count(*) from public.brands union all
    select 'departments', count(*) from public.departments union all
    select 'product_activities', count(*) from public.product_activities union all
    select 'product_audiences', count(*) from public.product_audiences union all
    select 'product_variants', count(*) from public.product_variants union all
    select 'products', count(*) from public.products) c $q$, 'eq:' || :'sync_catalog');
\endif
reset role;

-- ---------- revocation ----------
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"0a5c5e11-5f1c-4d0e-9b7a-0000000005c3","role":"authenticated"}', false);
select pg_temp.chk('old sync user works while listed', $q$ select (omnispace_sync.meta() is not null)::text $q$, 'eq:true');
reset role;
delete from omnispace_sync.allowed_user where user_id = '0a5c5e11-5f1c-4d0e-9b7a-0000000005c3';
set role authenticated;
select pg_temp.chk('old sync user denied once removed from the list', $q$ select omnispace_sync.meta()::text $q$, 'err:42501');
reset role;
insert into omnispace_sync.allowed_user (user_id) values ('0a5c5e11-5f1c-4d0e-9b7a-0000000005c3');
delete from auth.users where id = '0a5c5e11-5f1c-4d0e-9b7a-0000000005c3';
select pg_temp.chk('deleting the auth user removes its allow-list row',
  $q$ select count(*)::text from omnispace_sync.allowed_user where user_id = '0a5c5e11-5f1c-4d0e-9b7a-0000000005c3' $q$, 'eq:0');
select pg_temp.chk('main sync user still listed',
  $q$ select count(*)::text from omnispace_sync.allowed_user $q$, 'eq:1');

-- ---------- report ----------
select case when ok then 'PASS  ' else 'FAIL  ' end || name || case when ok then '' else '  [' || coalesce(detail, '') || ']' end
from results order by n;
select 'SYNC_ACCESS_RESULT ' || count(*) filter (where ok) || '/' || count(*) filter (where not ok) from results;
