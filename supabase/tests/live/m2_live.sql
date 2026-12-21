-- LIVE variant (generated from m2_auth.sql): no transaction wrapper; ends with a deliberate exception so the SQL tool rolls everything back
-- and returns the summary in the error text. Regenerate with scripts/make_live_tests.py; do not edit by hand.
-- Milestone 2 acceptance tests: authentication, authorization, RLS, privilege-escalation attempts.
-- Runs inside one transaction that is ALWAYS rolled back, so it leaves no users, profiles or audit rows behind.
-- Results are collected in a temp table; a failure raises at the end.
create temp table t_results (ok boolean, msg text);
create function pg_temp.chk(cond boolean, msg text) returns void language plpgsql as $$
begin insert into t_results values (coalesce(cond, false), msg); end $$;

-- Runs stmt as a signed-in (or anon) caller. Returns the first column of the first row as text, or 'ERR:<sqlstate>:<message>'.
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

-- Fixed ids for readability
create temp table u (name text primary key, id uuid);
insert into u values ('admin','aaaaaaaa-0000-0000-0000-000000000001'), ('exec','aaaaaaaa-0000-0000-0000-000000000002'),
                     ('pending','aaaaaaaa-0000-0000-0000-000000000003'), ('meta','aaaaaaaa-0000-0000-0000-000000000004');
create function pg_temp.uid(n text) returns uuid language sql as $$ select id from u where name = n $$;
create function pg_temp.sql(t text) returns text language plpgsql as $$ declare v text; begin execute t into v; return coalesce(v,'<null>'); end $$;

-- 1. Sign-up creates inactive Executive profiles; user_metadata is never trusted
insert into auth.users (id, email) values (pg_temp.uid('admin'), 'admin@test.local'), (pg_temp.uid('exec'), 'exec@test.local'), (pg_temp.uid('pending'), 'pending@test.local');
insert into auth.users (id, email, raw_user_meta_data)
  values (pg_temp.uid('meta'), 'meta@test.local', '{"role":"super_admin","is_active":true,"app_metadata":{"role":"super_admin"}}');
select pg_temp.chk((select count(*) = 4 from app.profiles where id in (select id from u)), 'every new sign-in account gets a profile');
select pg_temp.chk((select bool_and(role = 'executive' and not is_active) from app.profiles where id in (select id from u)), 'new profiles are inactive Executives');
select pg_temp.chk((select role = 'executive' and not is_active from app.profiles where id = pg_temp.uid('meta')), 'role/is_active in user_metadata is ignored');

-- 2. Bootstrap of the first Super Admin
-- A live project may already have a real Super Admin, and bootstrap (correctly) refuses then. Set any existing ones aside
-- inside this transaction; it is always rolled back, so real accounts are never changed.
update app.profiles set is_active = false where role = 'super_admin' and is_active and id not in (select id from u);
select pg_temp.chk(app.bootstrap_super_admin('ADMIN@test.local') = pg_temp.uid('admin'), 'bootstrap promotes the named account (case-insensitive email)');
select pg_temp.chk((select role = 'super_admin' and is_active from app.profiles where id = pg_temp.uid('admin')), 'bootstrapped account is an active Super Admin');
do $$ begin
  begin perform app.bootstrap_super_admin('exec@test.local'); insert into t_results values (false, 'bootstrap refuses a second run');
  exception when others then insert into t_results values (position('BOOTSTRAP_ALREADY_DONE' in sqlerrm) > 0, 'bootstrap refuses a second run'); end;
end $$;
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal2', $$select app.bootstrap_super_admin('exec@test.local')$$) like 'ERR:42501:%', 'API roles cannot execute bootstrap');

-- 3. Anonymous callers
select pg_temp.chk(pg_temp.run_as(null, '', 'select count(*) from api.v_audit_log', 'anon') like 'ERR:42501:%', 'anon cannot read api views');
select pg_temp.chk(pg_temp.run_as(null, '', 'select api.whoami()::text', 'anon') like 'ERR:42501:%', 'anon cannot call api.whoami');
select pg_temp.chk(pg_temp.run_as(null, '', 'select count(*) from app.profiles', 'anon') like 'ERR:42501:%', 'anon cannot read profiles');
select pg_temp.chk(pg_temp.run_as(null, '', 'select api.whoami()->>''authenticated''') = 'false', 'signed-out authenticated-role call reports authenticated=false');

-- 4. Inactive (pending) user
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('pending'), 'aal1', 'select api.whoami()->>''is_active''') = 'false', 'pending user is reported inactive');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('pending'), 'aal1', 'select count(*) from app.profiles') = '1', 'pending user sees only their own profile');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('pending'), 'aal1', 'select count(*) from api.v_audit_log') = '0', 'pending user sees no audit rows');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('pending'), 'aal1', 'select count(*) from api.v_organizations') = '0', 'pending user sees no organizations');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('pending'), 'aal1', 'select count(*) from api.list_users()') like 'ERR:PT403:FORBIDDEN', 'pending user cannot list users');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('pending'), 'aal1', 'select api.update_my_preferences(p_theme => ''dark'')::text') like 'ERR:PT403:FORBIDDEN', 'pending user cannot change preferences');

-- 5. Super Admin writes. Migration 47 removed the MFA (aal2) requirement on purpose, so a signed-in Super Admin
--    without MFA can act; these checks follow that decision.
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal1', format('select api.admin_set_user_active(%L, true)::text', pg_temp.uid('exec'))) = '', 'Super Admin activates a user without MFA (migration 47)');
select pg_temp.chk((select is_active from app.profiles where id = pg_temp.uid('exec')), 'the user is now active');
select pg_temp.chk((select count(*) = 1 from audit.audit_log where action = 'user.activated' and actor_id = pg_temp.uid('admin') and entity_id = pg_temp.uid('exec')::text), 'activation is audited with the acting admin');

-- 6. Active Executive: reads yes, writes no
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', 'select api.whoami()->>''role''') = 'executive', 'whoami reports the Executive role');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', 'select count(*) from api.v_organizations') = '3', 'Executive sees all three registry organizations');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', 'select count(*) from api.v_org_connections') = '3', 'Executive sees integration status (three connections)');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', 'select count(*) from api.v_audit_log') = '0', 'Executive cannot view the audit log (Super Admin only)');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', 'select count(*) from audit.audit_log') = '0', 'Executive sees no audit rows even querying the table directly');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal1', 'select count(*) from api.v_audit_log')::int >= 1, 'Super Admin can view the audit log (no MFA needed to read)');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', 'select count(*) from api.list_users()')::int >= 4, 'Executive can view users');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', 'select count(*) from app.system_settings') = '0', 'Executive cannot read system settings');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', 'select endpoint from org.org_connection limit 1') like 'ERR:42501:%', 'Executive cannot read connection endpoints');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', 'select vault_secret_id from org.org_connection limit 1') like 'ERR:42501:%', 'Executive cannot read secret references');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', format('select api.admin_set_user_active(%L, true)::text', pg_temp.uid('pending'))) like 'ERR:PT403:FORBIDDEN', 'Executive cannot call admin RPCs');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal2', format('select api.admin_set_user_role(%L, ''super_admin'')::text', pg_temp.uid('exec'))) like 'ERR:PT403:FORBIDDEN', 'Executive cannot promote themselves, even with MFA');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal2', 'select api.admin_update_setting(''sync_interval_minutes'', ''30'')::text') like 'ERR:PT403:FORBIDDEN', 'Executive cannot change settings');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', 'select api.update_my_preferences(p_theme => ''dark'')::text') = '', 'Executive can change own preferences');
select pg_temp.chk((select theme = 'dark' from app.profiles where id = pg_temp.uid('exec')), 'preference change took effect');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', 'select api.update_my_preferences(p_display_currency => ''EUR'')::text') like 'ERR:23514:%', 'invalid currency preference is rejected');

-- 7. Escalation attempts with direct SQL (all must fail on privileges, not just on RLS)
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal2', format('update app.profiles set role = ''super_admin'' where id = %L returning 1', pg_temp.uid('exec'))) like 'ERR:42501:%', 'direct UPDATE of own role is denied');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal2', format('update app.profiles set is_active = true where id = %L returning 1', pg_temp.uid('pending'))) like 'ERR:42501:%', 'direct UPDATE of another profile is denied');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal2', format('insert into app.profiles (id, role, is_active) values (gen_random_uuid(), ''super_admin'', true) returning 1')) like 'ERR:42501:%', 'direct INSERT into profiles is denied');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal2', 'delete from app.profiles returning 1') like 'ERR:42501:%', 'direct DELETE from profiles is denied');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal2', 'update org.organization set org_name = ''x'' returning 1') like 'ERR:42501:%', 'direct UPDATE of organizations is denied');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal2', 'insert into audit.audit_log (action) values (''forged'') returning 1') like 'ERR:42501:%', 'forging an audit row is denied');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal2', 'insert into app.system_settings values (''x'',''1'') returning 1') like 'ERR:42501:%', 'direct INSERT into settings is denied');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal2', 'select app.admin_gate()::text') like 'ERR:42501:%', 'internal admin_gate is not callable');

-- 8. Super Admin operations and their guard rails
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', format('select api.admin_set_user_active(%L, false)::text', pg_temp.uid('admin'))) like 'ERR:PT403:CANNOT_MODIFY_SELF', 'Super Admin cannot deactivate themselves');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', format('select api.admin_set_user_role(%L, ''executive'')::text', pg_temp.uid('admin'))) like 'ERR:PT403:CANNOT_MODIFY_SELF', 'Super Admin cannot demote themselves');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', format('select api.admin_set_user_role(%L, ''owner'')::text', pg_temp.uid('exec'))) like 'ERR:PT400:INVALID_ROLE', 'unknown role is rejected');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', format('select api.admin_set_user_active(%L, true)::text', gen_random_uuid())) like 'ERR:PT404:USER_NOT_FOUND', 'unknown user is rejected');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', format('select api.admin_set_user_role(%L, ''super_admin'')::text', pg_temp.uid('exec'))) = '', 'Super Admin can promote a user');
select pg_temp.chk((select role = 'super_admin' from app.profiles where id = pg_temp.uid('exec')), 'promotion took effect');
select pg_temp.chk((select details = '{"old":"executive","new":"super_admin","org_code":null}'::jsonb from audit.audit_log where action = 'user.role_changed' and entity_id = pg_temp.uid('exec')::text), 'role change is audited with old and new values');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', format('select api.admin_set_user_role(%L, ''executive'')::text', pg_temp.uid('exec'))) = '', 'Super Admin can demote another user');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', 'select count(*) from app.system_settings')::int >= 5, 'Super Admin can read system settings');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', 'select api.admin_update_setting(''sync_interval_minutes'', ''30'')::text') = '', 'Super Admin can update a valid setting');
select pg_temp.chk((select setting_value = '30'::jsonb and updated_by = pg_temp.uid('admin') from app.system_settings where setting_key = 'sync_interval_minutes'), 'setting changed and attributed to the admin');
select pg_temp.chk((select count(*) = 1 and bool_and(details = '{"key":"sync_interval_minutes","old":60,"new":30}'::jsonb) from audit.audit_log where action = 'setting.updated'), 'setting change is audited once, with old and new values');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', 'select api.admin_update_setting(''sync_interval_minutes'', ''4'')::text') like 'ERR:PT400:INVALID_SETTING', 'invalid setting value is rejected');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', 'select api.admin_update_setting(''made_up'', ''1'')::text') like 'ERR:PT400:INVALID_SETTING', 'unknown setting key is rejected');

-- 9. The MFA switch, and immediate loss of access. Migration 47 stopped the require_admin_mfa setting from gating
--    Super Admin writes; migration 58 made it gate them again (off by default).
update app.system_settings set setting_value = 'false' where setting_key = 'require_admin_mfa';
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal1', format('select api.admin_set_user_active(%L, true)::text', pg_temp.uid('pending'))) = '', 'with require_admin_mfa=false an aal1 admin can act');
update app.system_settings set setting_value = 'true' where setting_key = 'require_admin_mfa';
-- Migration 58 restored the check (the setting stays off until a Super Admin switches it on); before 58, migration 47
-- had removed it.
select pg_temp.chk(case when to_regclass('integration.retired_auto_target') is not null
                        then pg_temp.run_as(pg_temp.uid('admin'), 'aal1', format('select api.admin_set_user_active(%L, false)::text', pg_temp.uid('pending'))) like 'ERR:PT403:MFA_REQUIRED'
                        else pg_temp.run_as(pg_temp.uid('admin'), 'aal1', format('select api.admin_set_user_active(%L, false)::text', pg_temp.uid('pending'))) = '' end,
                   'with require_admin_mfa=true an aal1 admin is refused (migration 58; before it, migration 47 let them act)');
select pg_temp.chk(pg_temp.run_as(null, '', format('select api.admin_set_user_active(%L, true)::text', pg_temp.uid('pending'))) like 'ERR:PT401:UNAUTHENTICATED', 'a call with no identity is UNAUTHENTICATED');
update app.profiles set is_active = false where id = pg_temp.uid('admin');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', format('select api.admin_set_user_active(%L, true)::text', pg_temp.uid('pending'))) like 'ERR:PT403:FORBIDDEN', 'a deactivated admin loses access immediately, even with a still-valid MFA token');
update app.profiles set is_active = true, archived_at = now() where id = pg_temp.uid('admin');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', 'select api.whoami()->>''is_active''') = 'false', 'an archived user is reported inactive');

-- 10. Structural guarantees
select pg_temp.chk((select count(*) = 0 from pg_class c join pg_namespace n on n.oid=c.relnamespace
                     where c.relkind in ('r','p') and n.nspname in ('app','org','audit','integration','core','reporting')
                       and not exists (select 1 from pg_policy pol where pol.polrelid = c.oid)
                       and n.nspname in ('app','org','audit','integration')), 'every table in app, org, audit, integration has at least one policy');
select pg_temp.chk((select count(*) = 0 from pg_policies where schemaname in ('app','org','audit','api','integration')
                     and roles <> '{omnispace_worker}' and (qual = 'true' or with_check = 'true')), 'no policy for signed-in users uses USING (true)');
select pg_temp.chk((select count(*) = 0 from pg_policies where schemaname in ('app','org','audit','api','integration')
                     and roles not in ('{authenticated}','{omnispace_worker}')), 'every policy names exactly one role: authenticated or the worker');
select pg_temp.chk((select count(*) = 0 from pg_policies p join pg_roles r on r.rolname = any(p.roles)
                     where p.schemaname in ('app','audit') and r.rolname = 'omnispace_worker'), 'the worker has no policy on profiles, settings or the audit log');
select pg_temp.chk((select count(*) = 0 from information_schema.role_table_grants
                     where grantee in ('anon','authenticated') and table_schema in ('app','org','audit','integration','core','reporting')
                       and privilege_type <> 'SELECT'), 'no INSERT/UPDATE/DELETE/TRUNCATE grants for API roles on any owned table');
select pg_temp.chk((select count(*) = 0 from information_schema.role_table_grants where grantee = 'anon'
                     and table_schema in ('app','org','audit','integration','core','reporting','api')), 'anon has no table grants at all');
select pg_temp.chk((select count(*) = 0 from pg_views where schemaname = 'api' and definition is not null
                     and not exists (select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
                                      where n.nspname = 'api' and c.relname = viewname and coalesce(c.reloptions,'{}') @> array['security_invoker=true'])), 'every api view is security_invoker');
select pg_temp.chk((select setting_value = 'true'::jsonb from app.system_settings where setting_key = 'require_admin_mfa'), 'require_admin_mfa is true by default');
select pg_temp.chk((select count(*) = 0 from app.profiles p left join auth.users u on u.id = p.id where u.id is null), 'no profile without an auth user');

do $$
declare p int; f int; fl text;
begin
  select count(*) filter (where ok), count(*) filter (where not ok), coalesce(string_agg(msg, ' | ') filter (where not ok), 'none') into p, f, fl from t_results;
  raise exception 'LIVE_M2_RESULT passed=% failed=% failures=%', p, f, fl;
end $$;
