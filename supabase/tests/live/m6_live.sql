-- LIVE variant (generated from m6_runner.sql): no transaction wrapper; ends with a deliberate exception so the SQL tool rolls everything back
-- and returns the summary in the error text. Regenerate with scripts/make_live_tests.py; do not edit by hand.
-- Milestone 6 acceptance tests (SQL side of the sync runner, migration 29): connection configuration, due logic,
-- credentials, batches, cursor, checkpoint + watermark, run status, privileges. One transaction, ALWAYS rolled back.
-- The runner itself (HTTP, paging, retries) is tested by supabase/functions/sync-runner/test/run_tests.mjs.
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
insert into k values ('admin','eeeeeeee-0000-0000-0000-000000000001'), ('exec','eeeeeeee-0000-0000-0000-000000000002'),
                     ('pending','eeeeeeee-0000-0000-0000-000000000003');
insert into k select 'psg',  org_key::text from org.organization where org_code = 'PSG';
insert into k select 'kpop', org_key::text from org.organization where org_code = 'KPOP';
insert into k select 'psg_src',  source_system_key::text from org.source_system where system_code = 'PSG_PROGEAR';
insert into k select 'kpop_src', source_system_key::text from org.source_system where system_code = 'KPOP_HAVEN';
create function pg_temp.k(n text) returns text language sql as $$ select val from k where name = n $$;
create function pg_temp.uid(n text) returns uuid language sql as $$ select val::uuid from k where name = n $$;
insert into auth.users (id, email) select val::uuid, name || '@m6.test' from k where name in ('admin','exec','pending');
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

create function pg_temp.adm(stmt text, aal text default 'aal2') returns text language sql as $$ select pg_temp.run_as(pg_temp.uid('admin'), aal, stmt) $$;
create function pg_temp.conf(org text, ep text, key text, email text, pw text) returns text language sql as $$
  select pg_temp.adm(format('select api.admin_configure_connection(%L, %L, %L, %L, %L)::text', org, ep, key, email, pw)) $$;
create function pg_temp.conn(org text) returns org.org_connection language sql as $$
  select c.* from org.org_connection c join org.organization o using (org_key) where o.org_code = org $$;
insert into s values ('pw', to_jsonb('correct-horse-battery-staple-42'::text));
create function pg_temp.pw() returns text language sql as $$ select val #>> '{}' from s where name = 'pw' $$;

-- ============ 1. Configuration RPCs ============
select pg_temp.chk(pg_temp.conf('PSG', 'https://abcdefghijklmnopqrst.supabase.co', 'sb_publishable_abcdefghij123', 'sync@psg.test', pg_temp.pw()) = '',
                   'a Super Admin with MFA configures a connection');
select pg_temp.chk((select transport = 'data_api' and endpoint = 'https://abcdefghijklmnopqrst.supabase.co' and vault_secret_id is not null
                       and publishable_key = 'sb_publishable_abcdefghij123' and sync_email = 'sync@psg.test' from pg_temp.conn('PSG')),
                   'the connection row holds endpoint, key, e-mail and only a Vault id for the password');
select pg_temp.chk((select decrypted_secret = pg_temp.pw() from vault.decrypted_secrets where id = (select vault_secret_id from pg_temp.conn('PSG'))),
                   'the password is stored in Vault');
select pg_temp.chk((select count(*) = 0 from (select row_to_json(c)::text t from org.org_connection c
                     union all select details::text from audit.audit_log) x where t like '%' || pg_temp.pw() || '%'),
                   'the password appears in no table row and no audit entry');
select pg_temp.chk((select count(*) = 1 from audit.audit_log where action = 'connection.configured'), 'configuring is audited');
select pg_temp.keep('vid', to_jsonb((select vault_secret_id from pg_temp.conn('PSG'))::text));
select pg_temp.conf('PSG', 'https://abcdefghijklmnopqrst.supabase.co', 'sb_publishable_abcdefghij123', 'sync@psg.test', 'a-new-password-1234567');
select pg_temp.chk((select vault_secret_id::text = (select val #>> '{}' from s where name = 'vid') from pg_temp.conn('PSG'))
               and (select decrypted_secret = 'a-new-password-1234567' from vault.decrypted_secrets where id = (select vault_secret_id from pg_temp.conn('PSG'))),
                   'reconfiguring updates the same Vault secret (rotation), no second secret');
select pg_temp.chk(pg_temp.conf('PSG', 'https://abcdefghijklmnopqrst.supabase.co', 'sb_secret_abcdefghijklmnop', 'sync@psg.test', pg_temp.pw()) like '%SECRET_KEY_REFUSED%',
                   'a secret key is refused');
select pg_temp.chk(pg_temp.conf('PSG', 'https://abcdefghijklmnopqrst.supabase.co',
                     'eyJhbGciOiJIUzI1NiJ9.eyJyb2xlIjoic2VydmljZV9yb2xlIn0.c2ln', 'sync@psg.test', pg_temp.pw()) like '%SECRET_KEY_REFUSED%',
                   'a service_role JWT is refused');
select pg_temp.chk(pg_temp.conf('PSG', 'https://abcdefghijklmnopqrst.supabase.co',
                     'eyJhbGciOiJIUzI1NiJ9.eyJyb2xlIjoiYW5vbiJ9.c2ln', 'sync@psg.test', pg_temp.pw()) = '',
                   'a legacy anon JWT is accepted');
select pg_temp.chk(pg_temp.conf('PSG', 'http://evil.example.com', 'sb_publishable_abcdefghij123', 'sync@psg.test', pg_temp.pw()) like '%BAD_ENDPOINT%', 'a non-Supabase endpoint is refused');
select pg_temp.chk(pg_temp.conf('PSG', 'https://abcdefghijklmnopqrst.supabase.co', 'sb_publishable_abcdefghij123', 'x''; drop table t; --@a.b', pg_temp.pw()) like '%BAD_SYNC_EMAIL%', 'a malformed e-mail is refused');
select pg_temp.chk(pg_temp.conf('PSG', 'https://abcdefghijklmnopqrst.supabase.co', 'sb_publishable_abcdefghij123', 'sync@psg.test', 'short') like '%WEAK_SYNC_PASSWORD%', 'a short password is refused');
-- Migration 47 removed the MFA requirement: without MFA the call passes the gate and reaches the checks.
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal1', format('select api.admin_configure_connection(%L,%L,%L,%L,%L)::text', 'PSG',
                     'http://not-supabase.example', 'sb_publishable_abcdefghij123', 'sync@psg.test', pg_temp.pw())) like '%BAD_ENDPOINT%',
                   'configuring without MFA reaches the checks (migration 47)');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal2', format('select api.admin_configure_connection(%L,%L,%L,%L,%L)::text', 'PSG',
                     'https://abcdefghijklmnopqrst.supabase.co', 'sb_publishable_abcdefghij123', 'sync@psg.test', pg_temp.pw())) like '%FORBIDDEN%',
                   'an Executive cannot configure connections');
select pg_temp.chk(pg_temp.adm('select api.admin_set_connection_enabled(''KPOP'', true)::text') like '%org_connection_enable_requires_config%',
                   'an unconfigured connection cannot be enabled');
select pg_temp.chk(pg_temp.adm('select api.admin_set_connection_enabled(''PSG'', true)::text') = '', 'the Super Admin enables the connection');
select pg_temp.chk((select is_enabled and status = 'never_synced' from pg_temp.conn('PSG'))
               and (select is_active from org.source_system where system_code = 'PSG_PROGEAR'),
                   'enabling turns on the connection and activates the source system');

-- ============ 2. What the worker may do ============
select pg_temp.chk((select count(*) = 1 and bool_and(org_code = 'PSG') from integration.due_connections(now())), 'a never-synced enabled connection is due');
select pg_temp.chk((select (val ->> 'sync_password') = pg_temp.pw() and val ->> 'sync_email' = 'sync@psg.test'
                           and val ->> 'publishable_key' like 'eyJ%'
                     from (select pg_temp.w(format('select integration.connection_credentials(%s::smallint)::text', pg_temp.k('psg')))::jsonb as val) x),
                   'the worker gets the endpoint, key, e-mail and decrypted password for an enabled connection');
select pg_temp.chk(pg_temp.w(format('select integration.connection_credentials(%s::smallint)::text', pg_temp.k('kpop'))) like '%CONNECTION_NOT_ENABLED%',
                   'no credentials for a disabled connection');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', format('select integration.connection_credentials(%s::smallint)::text', pg_temp.k('psg'))) like 'ERR:42501%',
                   'not even a Super Admin can read the password back');
select pg_temp.chk(pg_temp.w(format('select integration.record_capability(%s::smallint, %L)::text', pg_temp.k('psg'),
                     '{"organization_code":"KPOP","contract_version":"1.3","timezone":"Asia/Manila","currency_code":"PHP","order_time_precision":"date","tax_basis":"not_tracked","supports":{"returns":false,"expenses":false,"targets":false,"inventory_history":false,"channel":false}}')) like '%ORG_CODE_MISMATCH%',
                   'an adapter reporting another organization is refused');
select pg_temp.chk(pg_temp.w(format('select integration.record_capability(%s::smallint, %L)::text', pg_temp.k('psg'),
                     '{"organization_code":"PSG","contract_version":"1.3","timezone":"Asia/Manila","currency_code":"PHP","order_time_precision":"datetime","tax_basis":"not_tracked","supports":{"returns":true,"expenses":false,"targets":false,"inventory_history":false,"channel":false}}'))
                   = '["products", "order_lines", "returns", "control_totals"]', 'capabilities decide the entities, in dependency order');
select pg_temp.chk((select pg_temp.w(format('select integration.next_window(%s::smallint, %L)::text', pg_temp.k('psg_src'), 'order_lines'))::jsonb
                    = '{"since":"2023-12-31T16:00:00.000Z","after_key":null,"first_run":true}'::jsonb), 'a first backfill starts at 2024-01-01 Manila');

-- a window with rows, then an empty window
insert into s values ('b1', to_jsonb(pg_temp.w(format('select integration.open_batch(%s::smallint, %s::smallint, %L, %L, %L, null, %L)::text', pg_temp.k('psg'), pg_temp.k('psg_src'),
  'order_lines', 'backfill', '2026-11-01T00:00:00Z', '2026-11-30T00:00:00Z'))));
create function pg_temp.b1() returns uuid language sql as $$ select (val #>> '{}')::uuid from s where name = 'b1' $$;
select pg_temp.chk((select status = 'running' from integration.sync_batch where batch_id = pg_temp.b1()), 'open_batch opens a running batch');
select pg_temp.chk(pg_temp.w(format('select integration.record_cursor(%L, %L, %L)::text', pg_temp.b1(), '2026-11-20T00:00:00Z', 'L9')) = '',
                   'the cursor is recorded');
select pg_temp.chk(pg_temp.w(format('select integration.record_cursor(%L, %L, %L)::text', pg_temp.b1(), '2026-11-19T00:00:00Z', 'L1')) like '%CURSOR_REGRESSION_IN_BATCH%',
                   'the cursor cannot move backwards inside a batch');
select pg_temp.chk((pg_temp.w(format('select integration.finish_batch(%L)::text', pg_temp.b1())))::jsonb = '{"status":"succeeded","checkpoint":"advanced","window_complete":true}'::jsonb,
                   'finishing a batch advances the checkpoint and the watermark');
select pg_temp.chk((select pg_temp.w(format('select integration.next_window(%s::smallint, %L)::text', pg_temp.k('psg_src'), 'order_lines'))::jsonb
                    = '{"since":"2026-11-30T00:00:00.000Z","after_key":null,"first_run":false}'::jsonb), 'the next window starts at the end of the scanned window');
insert into s values ('b2', to_jsonb(pg_temp.w(format('select integration.open_batch(%s::smallint, %s::smallint, %L, %L, %L, null, %L)::text', pg_temp.k('psg'), pg_temp.k('psg_src'),
  'order_lines', 'incremental', '2026-11-30T00:00:00Z', '2026-12-05T00:00:00Z'))));
select pg_temp.w(format('select integration.finish_batch(%L)::text', (select val #>> '{}' from s where name = 'b2')));
select pg_temp.chk((select scanned_until = '2026-12-05T00:00:00Z' from integration.sync_watermark where entity = 'order_lines')
               and (select cursor_key = 'L9' from integration.sync_checkpoint where entity = 'order_lines'),
                   'an empty window moves the watermark, not the checkpoint');
-- a budget stop inside a window: only the checkpoint moves
insert into s values ('b3', to_jsonb(pg_temp.w(format('select integration.open_batch(%s::smallint, %s::smallint, %L, %L, %L, null, %L)::text', pg_temp.k('psg'), pg_temp.k('psg_src'),
  'order_lines', 'incremental', '2026-12-05T00:00:00Z', '2026-12-10T00:00:00Z'))));
select pg_temp.w(format('select integration.record_cursor(%L, %L, %L)::text', (select val #>> '{}' from s where name = 'b3'), '2026-12-07T00:00:00Z', 'L20'));
select pg_temp.w(format('select integration.finish_batch(%L, null, false)::text', (select val #>> '{}' from s where name = 'b3')));
select pg_temp.chk((select pg_temp.w(format('select integration.next_window(%s::smallint, %L)::text', pg_temp.k('psg_src'), 'order_lines'))::jsonb
                    = '{"since":"2026-12-07T00:00:00.000Z","after_key":"L20","first_run":false}'::jsonb),
                   'after a budget stop the next window resumes from the last row received');
insert into s values ('b4', to_jsonb(pg_temp.w(format('select integration.open_batch(%s::smallint, %s::smallint, %L, %L, %L, null, %L)::text', pg_temp.k('psg'), pg_temp.k('psg_src'),
  'products', 'incremental', '2026-12-05T00:00:00Z', '2026-12-10T00:00:00Z'))));
select pg_temp.chk((pg_temp.w(format('select integration.finish_batch(%L, %L)::text', (select val #>> '{}' from s where name = 'b4'), 'SOURCE_UNREACHABLE')))::jsonb ->> 'status' = 'failed',
                   'a failed batch closes as failed');
select pg_temp.chk(not exists (select 1 from integration.sync_watermark where entity = 'products')
               and not exists (select 1 from integration.sync_checkpoint where entity = 'products'),
                   'a failed batch moves neither checkpoint nor watermark');

-- ============ 3. Run status and freshness ============
select pg_temp.w(format('select integration.finish_run(%s::smallint, false, %L)::text', pg_temp.k('psg'), 'AUTH_FAILED'));
select pg_temp.chk((select status = 'failed' and last_error_code = 'AUTH_FAILED' and last_success_at is null from pg_temp.conn('PSG')), 'a failed run is recorded with its code');
select pg_temp.w(format('select integration.finish_run(%s::smallint, true, null, true)::text', pg_temp.k('psg')));
select pg_temp.chk((select status = 'ok' and last_error_code is null and last_success_at is not null and sync_requested_at is not null from pg_temp.conn('PSG')),
                   'a run that stopped with work left stays due (sync_requested_at set)');
select pg_temp.chk((select count(*) = 1 from integration.due_connections(now())), 'so it is due again');
select pg_temp.w(format('select integration.finish_run(%s::smallint, true)::text', pg_temp.k('psg')));
select pg_temp.chk((select count(*) = 0 from integration.due_connections(now())) and (select count(*) = 1 from integration.due_connections(now() + interval '61 minutes')),
                   'a finished run is due again after its 60-minute schedule');
select pg_temp.chk(pg_temp.adm('select api.admin_request_sync(''PSG'')::text') = '', 'the Super Admin requests Sync now');
select pg_temp.chk((select count(*) = 1 from integration.due_connections(now())),
                   'Sync now makes it due immediately');
select pg_temp.chk(pg_temp.w(format('select integration.mark_stale(%L)::text', now() + interval '100 minutes')) = '0', 'not stale after one interval and a half');
select pg_temp.chk(pg_temp.w(format('select integration.mark_stale(%L)::text', now() + interval '121 minutes')) = '1', 'mark_stale finds the one connection');
select pg_temp.chk((select status = 'stale' from pg_temp.conn('PSG')), 'no success for two intervals marks the connection stale');
select pg_temp.chk(pg_temp.adm('select api.admin_set_connection_enabled(''PSG'', false)::text') = '', 'the Super Admin disables the connection');
select pg_temp.chk((select status = 'paused' and not is_enabled from pg_temp.conn('PSG')) and (select count(*) = 0 from integration.due_connections(now())),
                   'disabling pauses the connection; nothing is due');

-- ============ 4. Privileges ============
select pg_temp.chk((select bool_and(has_function_privilege('omnispace_worker', p.oid, 'execute') and not has_function_privilege('authenticated', p.oid, 'execute')
                                    and not has_function_privilege('anon', p.oid, 'execute'))
                    from pg_proc p where p.pronamespace = 'integration'::regnamespace
                     and p.proname in ('due_connections','connection_credentials','record_capability','next_window','open_batch','record_cursor','finish_batch','finish_run','mark_stale')),
                   'the runner functions are executable by the worker only');
select pg_temp.chk((select rolcanlogin = false from pg_roles where rolname = 'omnispace_worker'), 'the worker role is still NOLOGIN (no password exists)');
select pg_temp.chk(pg_has_role('postgres', 'omnispace_worker', 'member'), 'the connecting role may switch to the worker (SET ROLE)');
select pg_temp.chk((select relrowsecurity from pg_class where oid = 'integration.sync_watermark'::regclass), 'the watermark table has RLS');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('pending'), 'aal1', 'select count(*)::text from integration.sync_watermark') = '0'
               and pg_temp.run_as(pg_temp.uid('exec'), 'aal1', 'select (count(*) > 0)::text from integration.sync_watermark') = 'true',
                   'active users can see sync progress; inactive users cannot');

do $$
declare p int; f int; fl text;
begin
  select count(*) filter (where ok), count(*) filter (where not ok), coalesce(string_agg(msg, ' | ') filter (where not ok), 'none') into p, f, fl from t_results;
  raise exception 'LIVE_M6_RESULT passed=% failed=% failures=%', p, f, fl;
end $$;
