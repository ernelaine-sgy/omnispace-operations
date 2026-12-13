-- LIVE variant (generated from m7_data_integration.sql): no transaction wrapper; ends with a deliberate exception so the SQL tool rolls everything back
-- and returns the summary in the error text. Regenerate with scripts/make_live_tests.py; do not edit by hand.
-- Milestone 7 acceptance tests (migration 30): the Data Integration overview function. One transaction, ALWAYS rolled back.
--
grant omnispace_worker to current_user;

create temp table t_results (ok boolean, msg text);
create function pg_temp.chk(cond boolean, msg text) returns void language plpgsql as $$
begin insert into t_results values (coalesce(cond, false), msg); end $$;
create function pg_temp.run_as(p_uid uuid, p_aal text, stmt text, p_role text default 'authenticated') returns text
language plpgsql as $$
declare v text;
begin
  perform set_config('request.jwt.claims',
    case when p_uid is null then '' else json_build_object('sub', p_uid, 'aal', p_aal, 'role', p_role)::text end, true);
  begin
    execute format('set local role %I', p_role);
    execute stmt into v;
  exception when others then v := 'ERR:' || sqlstate || ':' || sqlerrm;
  end;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return coalesce(v, '<null>');
end $$;
create function pg_temp.w(stmt text) returns text language sql as $$ select pg_temp.run_as(null, '', stmt, 'omnispace_worker') $$;

create temp table k (name text primary key, val text);
insert into k values ('admin','f7f7f7f7-0000-0000-0000-000000000001'), ('exec','f7f7f7f7-0000-0000-0000-000000000002'),
                     ('pending','f7f7f7f7-0000-0000-0000-000000000003');
insert into k select 'psg',  org_key::text from org.organization where org_code = 'PSG';
insert into k select 'kpop', org_key::text from org.organization where org_code = 'KPOP';
insert into k select 'psg_src',  source_system_key::text from org.source_system where system_code = 'PSG_PROGEAR';
insert into k select 'kpop_src', source_system_key::text from org.source_system where system_code = 'KPOP_HAVEN';
create function pg_temp.k(n text) returns text language sql as $$ select val from k where name = n $$;
create function pg_temp.uid(n text) returns uuid language sql as $$ select val::uuid from k where name = n $$;
insert into auth.users (id, email) select val::uuid, name || '@m7.test' from k where name in ('admin','exec','pending');
update app.profiles set is_active = true, role = 'super_admin' where id = pg_temp.uid('admin');
update app.profiles set is_active = true where id = pg_temp.uid('exec');

-- A running batch for (org, entity), created as the worker would (queued -> running).
create function pg_temp.batch(org text, ent text) returns uuid language plpgsql as $$
declare b uuid;
begin
  insert into integration.sync_batch (org_key, source_system_key, entity, run_type, updated_since, updated_until)
  values (pg_temp.k(org)::smallint, pg_temp.k(org || '_src')::smallint, ent, 'incremental',
          '2026-01-01T00:00:00Z', '2026-12-31T00:00:00Z') returning batch_id into b;
  update integration.sync_batch set status = 'running', started_at = now() where batch_id = b;
  return b;
end $$;
-- Close a batch the way the runner will: partial when anything was rejected, else succeeded.
create function pg_temp.finish(b uuid) returns text language plpgsql as $$
declare s text;
begin
  update integration.sync_batch set status = case when records_rejected > 0 then 'partial' else 'succeeded' end,
         finished_at = now() where batch_id = b returning status into s;
  return s;
end $$;
create function pg_temp.page(ent text, data jsonb) returns jsonb language sql as $$
  select jsonb_build_object('entity', ent, 'contract_version', '1.3', 'generated_at', '2026-12-13T00:00:00.000Z',
    'updated_since', '2026-01-01T00:00:00.000Z', 'updated_until', '2026-12-31T00:00:00.000Z', 'after_key', null,
    'count', jsonb_array_length(data), 'next', null, 'data', data) $$;
-- load as the worker; returns the summary (or ERR:...)
create function pg_temp.load(b uuid, pg jsonb) returns jsonb language plpgsql as $$
declare v text;
begin
  v := pg_temp.w(format('select integration.load_page(%L::uuid, %L::jsonb)::text', b, pg));
  if v like 'ERR:%' then return jsonb_build_object('error', v); end if;
  return v::jsonb;
end $$;
-- a valid PSG order line; o overrides fields
create function pg_temp.ol(line_id text, order_id text, line_no int, o jsonb default '{}') returns jsonb language sql as $$
  select jsonb_build_object('organization_code', 'PSG', 'source_order_id', order_id, 'source_order_line_id', line_id,
    'line_no', line_no, 'order_ts', '2026-11-20T02:00:00.000Z', 'order_status', 'Completed', 'channel_type', 'Walk-in',
    'platform', null, 'region', 'Western Visayas', 'province', 'Negros Occidental', 'city', 'Bacolod City',
    'payment_method', 'GCash', 'customer_ref', 'CUST-1', 'source_product_id', 'P-1', 'quantity', 2,
    'unit_price', '500.00', 'discount_amount', '100.00', 'tax_amount', '0.00', 'shipping_fee', '0.00',
    'unit_cost', '300.00', 'cost_basis', 'standard', 'currency_code', 'PHP',
    'source_updated_at', '2026-11-20T02:00:00.000Z', 'discount_basis', 'tracked') || o $$;
create function pg_temp.line(line_id text) returns core.fact_sales_line language sql as $$
  select * from core.fact_sales_line where org_key = pg_temp.k('psg')::smallint and source_order_line_id = line_id $$;
create temp table s (name text primary key, val jsonb);
create function pg_temp.keep(n text, v jsonb) returns jsonb language sql as $$
  insert into s values (n, v) on conflict (name) do update set val = excluded.val returning val $$;

create function pg_temp.ov(who text, aal text default 'aal1') returns text language sql as $$
  select pg_temp.run_as(pg_temp.uid(who), aal, 'select api.admin_connection_overview()::text') $$;
create function pg_temp.row(org text) returns jsonb language sql as $$
  select r from jsonb_array_elements(pg_temp.ov('admin')::jsonb) r where r ->> 'org_code' = org $$;
-- configure PSG like the Super Admin RPC would (password into the Vault stub, never into the row)
update org.org_connection set transport = 'data_api', endpoint = 'https://abcdefghijklmnopqrst.supabase.co',
       publishable_key = 'sb_publishable_ABCDEFGHIJKLMNOPQRSTUVWXYZ1234', sync_email = 'sync@psg.test',
       vault_secret_id = vault.create_secret('a-very-secret-password-123', 'm7_test', '')
 where org_key = pg_temp.k('psg')::smallint;

-- ============ 1. Who may read it ============
select pg_temp.chk(pg_temp.ov('admin') like '[%', 'a Super Admin reads the overview (no MFA needed to read)');
select pg_temp.chk(pg_temp.ov('exec') like 'ERR:PT403:FORBIDDEN%', 'an Executive is refused');
select pg_temp.chk(pg_temp.ov('pending') like 'ERR:PT403:FORBIDDEN%', 'an inactive user is refused');
select pg_temp.chk(pg_temp.run_as(null, '', 'select api.admin_connection_overview()::text', 'anon') like 'ERR:42501%', 'anon cannot call it');
select pg_temp.chk((select jsonb_array_length(pg_temp.ov('admin')::jsonb) = 3), 'one row per organization (ZPU pending included)');

-- ============ 2. No secrets ============
select pg_temp.chk(pg_temp.ov('admin') not like '%a-very-secret-password-123%', 'the password never appears');
select pg_temp.chk(pg_temp.ov('admin') not like '%ABCDEFGHIJKLMNOPQRSTUVWXYZ1234%'
               and (select pg_temp.row('PSG') ->> 'publishable_key_masked' = 'sb_publishable_ABC…1234'), 'the publishable key is masked');
select pg_temp.chk((select (pg_temp.row('PSG') ->> 'password_stored')::boolean and not (pg_temp.row('KPOP') ->> 'password_stored')::boolean),
                   'only the presence of a stored password is reported');

-- ============ 3. Next scheduled sync (the runner's rule on the 5-minute tick) ============
select pg_temp.chk((select pg_temp.row('PSG') -> 'next_sync_at' = 'null'::jsonb), 'a disabled connection has no next sync');
update org.org_connection set is_enabled = true where org_key = pg_temp.k('psg')::smallint;
create function pg_temp.tick() returns timestamptz language sql as $$ select date_bin('5 minutes', now(), timestamptz '2000-01-01') + interval '5 minutes' $$;
select pg_temp.chk((select (pg_temp.row('PSG') ->> 'next_sync_at')::timestamptz = pg_temp.tick()), 'never synced: the next 5-minute tick');
update org.org_connection set last_success_at = now() - interval '7 minutes', status = 'ok' where org_key = pg_temp.k('psg')::smallint;
select pg_temp.chk((select (pg_temp.row('PSG') ->> 'next_sync_at')::timestamptz
                    = date_bin('5 minutes', now() - interval '7 minutes' + interval '60 minutes' - interval '1 microsecond', timestamptz '2000-01-01') + interval '5 minutes'),
                   'synced 7 minutes ago: last success + 60 minutes, rounded up to a 5-minute tick');
select pg_temp.chk((select (pg_temp.row('PSG') ->> 'next_sync_at')::timestamptz > now() + interval '50 minutes'), 'which is about 53 minutes away');
update org.org_connection set sync_requested_at = now() where org_key = pg_temp.k('psg')::smallint;
select pg_temp.chk((select (pg_temp.row('PSG') ->> 'next_sync_at')::timestamptz = pg_temp.tick()), 'Sync now: the next tick');
update org.org_connection set sync_requested_at = null, last_success_at = now() - interval '61 minutes' where org_key = pg_temp.k('psg')::smallint;
select pg_temp.chk((select (pg_temp.row('PSG') ->> 'next_sync_at')::timestamptz = pg_temp.tick()), 'overdue: the next tick');

-- ============ 4. Status details ============
update org.org_connection set last_error_code = 'AUTH_FAILED', status = 'failed' where org_key = pg_temp.k('psg')::smallint;
select pg_temp.chk((select pg_temp.row('PSG') ->> 'last_error_code' = 'AUTH_FAILED' and pg_temp.row('PSG') ->> 'status' = 'failed'), 'the last error code and status are shown');
select pg_temp.chk((select pg_temp.row('ZPU_PENDING') ->> 'registry_status' = 'pending' and pg_temp.row('ZPU_PENDING') ->> 'transport' = 'none' and pg_temp.row('ZPU_PENDING') ->> 'status' = 'not_configured'),
                   'ZPU is shown as pending with no connection');
select pg_temp.chk((select (pg_temp.row('PSG') ->> 'open_quarantine')::int = 0 and (pg_temp.row('PSG') ->> 'failed_batches_24h')::int = 0
                       and pg_temp.row('PSG') -> 'reconciliation' ->> 'days' = '0'), 'quarantine, failed batches and reconciliation counts are present');
select pg_temp.chk((select prosecdef and proconfig = array['search_path=""'] and provolatile = 's' from pg_proc where oid = 'api.admin_connection_overview()'::regprocedure),
                   'read-only (stable), runs as owner with an empty search_path');

do $$
declare p int; f int; fl text;
begin
  select count(*) filter (where ok), count(*) filter (where not ok), coalesce(string_agg(msg, ' | ') filter (where not ok), 'none') into p, f, fl from t_results;
  raise exception 'LIVE_M7_RESULT passed=% failed=% failures=%', p, f, fl;
end $$;
