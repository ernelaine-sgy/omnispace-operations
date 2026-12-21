-- LIVE variant (generated from m59_freshness.sql): no transaction wrapper; ends with a deliberate exception so the SQL tool rolls everything back
-- and returns the summary in the error text. Regenerate with scripts/make_live_tests.py; do not edit by hand.
-- Migration 59 acceptance tests: data freshness and the sync_failed rule. One transaction, ALWAYS rolled back.
-- Covers the review's T-17 (freshness shows when new data arrived, not only when the sync ran) and the failure alert.
grant omnispace_worker to current_user;

create temp table t_results (ok boolean, msg text);
create function pg_temp.chk(cond boolean, msg text) returns void language plpgsql as $$
begin insert into t_results values (coalesce(cond, false), msg); end $$;
create function pg_temp.run_as(p_uid uuid, stmt text, p_role text default 'authenticated') returns text language plpgsql as $$
declare v text;
begin
  perform set_config('request.jwt.claims',
    case when p_uid is null then '' else json_build_object('sub', p_uid, 'aal', 'aal1', 'role', p_role)::text end, true);
  begin
    execute format('set local role %I', p_role);
    execute stmt into v;
  exception when others then v := 'ERR:' || sqlstate || ':' || sqlerrm;
  end;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return coalesce(v, '<null>');
end $$;

create temp table k (name text primary key, val text);
insert into k values ('admin', 'eeeeeeee-0000-0000-0000-000000000001'), ('exec', 'eeeeeeee-0000-0000-0000-000000000002');
insert into k select 'psg', org_key::text from org.organization where org_code = 'PSG';
insert into k select 'psg_src', source_system_key::text from org.source_system where system_code = 'PSG_PROGEAR';
grant select on k to authenticated, omnispace_worker;
create function pg_temp.k(n text) returns text language sql as $$ select val from k where name = n $$;
create function pg_temp.uid(n text) returns uuid language sql as $$ select val::uuid from k where name = n $$;
insert into auth.users (id, email) select val::uuid, name || '@m59.test' from k where name in ('admin', 'exec');
update app.profiles set is_active = true, role = 'super_admin' where id = pg_temp.uid('admin');
update app.profiles set is_active = true, role = 'executive' where id = pg_temp.uid('exec');

-- PSG's connection is configured and switched on, as on the live database.
update org.org_connection set transport = 'pg_direct', endpoint = 'https://psg.example.test', vault_secret_id = gen_random_uuid(),
       is_enabled = true where org_key = pg_temp.k('psg')::smallint;

-- A batch that loaded 5 sale lines two days ago, and one that loaded nothing an hour ago.
create function pg_temp.batch(ent text, accepted int, finished timestamptz) returns uuid language plpgsql as $$
declare b uuid;
begin
  insert into integration.sync_batch (org_key, source_system_key, entity, run_type, updated_since, updated_until)
  values (pg_temp.k('psg')::smallint, pg_temp.k('psg_src')::smallint, ent, 'incremental', '2026-01-01T00:00:00Z', '2026-12-31T00:00:00Z')
  returning batch_id into b;
  update integration.sync_batch set status = 'running', started_at = finished - interval '1 minute' where batch_id = b;
  update integration.sync_batch set status = 'succeeded', finished_at = finished, records_received = accepted,
         records_accepted = accepted, records_processed = accepted where batch_id = b;
  return b;
end $$;
select pg_temp.batch('order_lines', 5, now() - interval '2 days');
select pg_temp.batch('inventory_snapshots', 3, now() - interval '5 hours');
select pg_temp.batch('order_lines', 0, now() - interval '1 hour');
select integration.finish_run(pg_temp.k('psg')::smallint, true, null, false);

-- ---------------------------------------------------------------- T-17 freshness
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'select count(*) from api.data_freshness_v1()')::int >= 2,
                   'an Executive sees freshness for every live organization');
select pg_temp.chk(pg_temp.run_as(null, 'select count(*) from api.data_freshness_v1()') like 'ERR:%', 'signed-out callers get nothing');
-- the checks below read as the Executive (the function refuses callers who are not signed in and active)
select set_config('request.jwt.claims', json_build_object('sub', pg_temp.uid('exec'), 'role', 'authenticated')::text, true);
select pg_temp.chk((select last_sync_at > now() - interval '1 minute' from api.data_freshness_v1() where org_code = 'PSG'),
                   'last_sync_at is the run that just finished');
-- Expected values come from the batches table, so the test also holds on a database that has real batches.
select pg_temp.chk((select newest_data_at from api.data_freshness_v1() where org_code = 'PSG')
                     = (select max(finished_at) from integration.sync_batch where org_key = pg_temp.k('psg')::smallint
                         and status in ('succeeded', 'partial') and records_accepted > 0)
               and (select newest_data_at from api.data_freshness_v1() where org_code = 'PSG') >= now() - interval '5 hours 1 minute',
                   'newest_data_at is the newest batch that loaded records');
select pg_temp.chk((select newest_data_at from api.data_freshness_v1() where org_code = 'PSG')
                     <> (select max(finished_at) from integration.sync_batch where org_key = pg_temp.k('psg')::smallint and records_accepted = 0)
                   or (select count(*) from integration.sync_batch where org_key = pg_temp.k('psg')::smallint and records_accepted = 0) = 0,
                   'a run that loaded nothing does not count as new data');
select pg_temp.chk((select newest_sales_at from api.data_freshness_v1() where org_code = 'PSG')
                     = (select max(finished_at) from integration.sync_batch where org_key = pg_temp.k('psg')::smallint
                         and entity = 'order_lines' and status in ('succeeded', 'partial') and records_accepted > 0),
                   'newest_sales_at is the newest batch that loaded sale lines');
select pg_temp.chk(not exists (select 1 from api.data_freshness_v1() f join org.organization o using (org_code)
                                where o.registry_status = 'pending'), 'pending organizations are left out');

-- ---------------------------------------------------------------- sync_failed alert
select pg_temp.chk((select count(*) = 1 from decision.insight_rule where rule_code = 'sync_failed' and audience = 'data' and enabled),
                   'the sync_failed rule exists, for Super Admins, switched on');
select integration.finish_run(pg_temp.k('psg')::smallint, false, 'BRIDGE_LOAD_ERROR', false);
select decision.evaluate();
select pg_temp.chk((select count(*) = 1 from decision.insight where rule_code = 'sync_failed' and status = 'open'
                     and org_key = pg_temp.k('psg')::smallint and severity = 'high'
                     and summary like '%BRIDGE_LOAD_ERROR%'), 'a failed run opens one high sync_failed insight naming the error');
select pg_temp.chk((select count(*) = 1 from app.notification n join decision.insight i on n.entity_id = i.insight_id::text
                     where i.rule_code = 'sync_failed' and n.user_id = pg_temp.uid('admin')),
                   'the Super Admin gets a bell notification in the same run');
select pg_temp.chk((select count(*) = 0 from app.notification n join decision.insight i on n.entity_id = i.insight_id::text
                     where i.rule_code = 'sync_failed' and n.user_id = pg_temp.uid('exec')),
                   'Executives are not notified about sync failures');
select decision.evaluate();
select pg_temp.chk((select count(*) = 1 and max(detection_count) = 2 from decision.insight where rule_code = 'sync_failed'),
                   'a second failed evaluation refreshes the same insight instead of opening another');
select integration.finish_run(pg_temp.k('psg')::smallint, true, null, false);
select decision.evaluate();
select pg_temp.chk((select status = 'cleared' from decision.insight where rule_code = 'sync_failed'),
                   'the insight clears by itself when the next run succeeds');
update decision.insight_rule set enabled = false where rule_code = 'sync_failed';
select integration.finish_run(pg_temp.k('psg')::smallint, false, 'BRIDGE_LOAD_ERROR', false);
select pg_temp.chk(not exists (select 1 from jsonb_array_elements(decision.signals()) s where s ->> 'rule_code' = 'sync_failed'),
                   'a switched-off rule raises nothing');
select pg_temp.chk(jsonb_typeof(decision.signals_base()) = 'array', 'the migration 42 rules still run unchanged');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'select jsonb_typeof(decision.signals())') like 'ERR:42501:%',
                   'signed-in users cannot call the rule engine directly');

do $$
declare p int; f int; fl text;
begin
  select count(*) filter (where ok), count(*) filter (where not ok), coalesce(string_agg(msg, ' | ') filter (where not ok), 'none') into p, f, fl from t_results;
  raise exception 'LIVE_M59_RESULT passed=% failed=% failures=%', p, f, fl;
end $$;
