-- LIVE variant (generated from m58_system_review.sql): no transaction wrapper; ends with a deliberate exception so the SQL tool rolls everything back
-- and returns the summary in the error text. Regenerate with scripts/make_live_tests.py; do not edit by hand.
-- Migration 58 acceptance tests (system review corrections). One transaction, ALWAYS rolled back.
-- Covers the review's tests T-03 (no generated targets), T-05 (two-step verification), T-06 (export audit),
-- T-07 (no CSV fact import) and T-12 (workflow dispatch audit).

create temp table t_results (ok boolean, msg text);
create function pg_temp.chk(cond boolean, msg text) returns void language plpgsql as $$
begin insert into t_results values (coalesce(cond, false), msg); end $$;
create function pg_temp.run_as(p_uid uuid, p_aal text, stmt text) returns text language plpgsql as $$
declare v text;
begin
  perform set_config('request.jwt.claims',
    case when p_uid is null then '' else json_build_object('sub', p_uid, 'aal', p_aal, 'role', 'authenticated')::text end, true);
  begin
    set local role authenticated;
    execute stmt into v;
  exception when others then v := 'ERR:' || sqlstate || ':' || sqlerrm;
  end;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return coalesce(v, '<null>');
end $$;

create temp table u (name text primary key, id uuid);
insert into u values ('admin', 'bbbbbbbb-0000-0000-0000-000000000001'), ('exec', 'bbbbbbbb-0000-0000-0000-000000000002'),
                     ('other', 'bbbbbbbb-0000-0000-0000-000000000003');
grant select on u to authenticated;
create function pg_temp.uid(n text) returns uuid language sql as $$ select id from u where name = n $$;
insert into auth.users (id, email) select id, name || '@m58.local' from u;
update app.profiles set role = 'super_admin', is_active = true where id = pg_temp.uid('admin');
update app.profiles set role = 'executive', is_active = true where id in (pg_temp.uid('exec'), pg_temp.uid('other'));

-- ---------------------------------------------------------------- T-05 two-step verification
select pg_temp.chk((select setting_value = 'false'::jsonb from app.system_settings where setting_key = 'require_admin_mfa'),
                   'migration 58 leaves the two-step setting as it was (off), so nobody is locked out');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal1', format('select api.admin_set_user_active(%L, false)::text', pg_temp.uid('other'))) = '',
                   'while the setting is off, a Super Admin acts with a password-only session');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal1', $q$select api.admin_update_setting('require_admin_mfa', 'true')::text$q$)
                   like 'ERR:PT403:MFA_ENROL_FIRST',
                   'two-step verification cannot be switched on from a password-only session (no self lock-out)');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', $q$select api.admin_update_setting('require_admin_mfa', 'true')::text$q$) = '',
                   'a verified (aal2) Super Admin switches two-step verification on');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal1', format('select api.admin_set_user_active(%L, true)::text', pg_temp.uid('other')))
                   like 'ERR:PT403:MFA_REQUIRED', 'with the setting on, a password-only Super Admin write is refused (MFA_REQUIRED)');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', format('select api.admin_set_user_active(%L, true)::text', pg_temp.uid('other'))) = '',
                   'with the setting on, the same write succeeds at aal2');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal2', format('select api.admin_set_user_active(%L, true)::text', pg_temp.uid('other')))
                   like 'ERR:PT403:FORBIDDEN', 'an Executive is still refused, even at aal2');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal1', 'select count(*) from api.v_audit_log')::int >= 1,
                   'reading stays open to a password-only Super Admin');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal2', $q$select api.admin_update_setting('require_admin_mfa', 'false')::text$q$) = '',
                   'a verified Super Admin can switch it off again');
select pg_temp.chk((select count(*) from audit.audit_log where action = 'setting.updated' and entity_id = 'require_admin_mfa'
                     and actor_id = pg_temp.uid('admin')) = 2, 'both switches are in the audit log');
-- a missing setting fails closed
delete from app.system_settings where setting_key = 'require_admin_mfa';
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal1', format('select api.admin_set_user_active(%L, false)::text', pg_temp.uid('other')))
                   like 'ERR:PT403:MFA_REQUIRED', 'if the setting row is missing, two-step verification is required (fail closed)');
insert into app.system_settings (setting_key, setting_value) values ('require_admin_mfa', 'false');

-- ---------------------------------------------------------------- T-06 export and report audit
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1',
                   $q$select api.log_export('olap_explorer', 'csv', 42, 'PHP', '{"orgs":["PSG"]}')->>'logged'$q$) = 'true',
                   'an Executive export is logged');
select pg_temp.chk((select count(*) from audit.audit_log where action = 'export.csv' and entity = 'olap_explorer'
                     and actor_id = pg_temp.uid('exec') and details->>'row_count' = '42' and details->'orgs' = '["PSG"]') = 1,
                   'the export audit row names the user, the screen and the row count');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1',
                   $q$select api.log_report_run('sales_by_month', 'Sales by month', '{}', 12, 340, 'success')::text$q$) = '0',
                   'a report run is logged');
select pg_temp.chk((select count(*) from audit.audit_log where action = 'report.run' and entity = 'sales_by_month'
                     and actor_id = pg_temp.uid('exec') and details->>'row_count' = '12') = 1, 'the report run audit row has the report and rows');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1',
                   $q$select api.log_report_run('sales_by_month', 'Sales by month', '{}', 0, null, 'error', 'TIMEOUT')::text$q$) = '0',
                   'a failed report run is logged');
select pg_temp.chk((select result from audit.audit_log where action = 'report.run' and details->>'error_code' = 'TIMEOUT') = 'failed',
                   'a failed report run is recorded as failed');
update app.profiles set is_active = false where id = pg_temp.uid('other');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('other'), 'aal1', $q$select api.log_export('x')::text$q$) like 'ERR:PT403:FORBIDDEN',
                   'an inactive account cannot write to the audit log');
select pg_temp.chk(pg_temp.run_as(null, 'aal1', $q$select api.log_export('x')::text$q$) like 'ERR:%', 'signed-out callers cannot either');

-- ---------------------------------------------------------------- T-12 workflow dispatch audit
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal1', $q$select api.log_workflow_dispatch('warehouse-sync.yml', 'main', 'success')::text$q$) = '',
                   'a Super Admin dispatch is logged');
select pg_temp.chk((select count(*) from audit.audit_log where action = 'workflow.dispatched' and entity_id = 'warehouse-sync.yml'
                     and details->>'ref' = 'main' and result = 'success') = 1, 'the dispatch audit row has the workflow and branch');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', $q$select api.log_workflow_dispatch('warehouse-sync.yml', 'main')::text$q$)
                   like 'ERR:PT403:FORBIDDEN', 'Executives cannot write dispatch records');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('admin'), 'aal1', $q$select api.log_workflow_dispatch('../../evil', 'main')::text$q$)
                   like 'ERR:PT400:INVALID_WORKFLOW', 'only workflow file names are accepted');

-- ---------------------------------------------------------------- T-07 no CSV fact import
select pg_temp.chk(to_regprocedure('api.admin_import_csv_rows(text,text,jsonb,text)') is null,
                   'the CSV import of sales, returns, expenses, targets and stock is gone');

-- ---------------------------------------------------------------- T-03 no generated targets
select pg_temp.chk(to_regprocedure('integration.generate_automated_targets(numeric)') is null, 'the target generator is gone');
select pg_temp.chk((select count(*) from core.fact_targets where source_target_id like 'AUTO-%') = 0,
                   'no system-generated target is left in core.fact_targets');
select pg_temp.chk(pg_temp.run_as(pg_temp.uid('exec'), 'aal1', 'select count(*) from integration.retired_auto_target') = '0'
               and pg_temp.run_as(pg_temp.uid('admin'), 'aal1', 'select count(*) from integration.retired_auto_target') = (select count(*)::text from integration.retired_auto_target),
                   'only Super Admins can read the retired rows');
select pg_temp.chk((select count(*) from audit.audit_log where action = 'migration.system_review_corrections') >= 1,
                   'the migration is in the audit log');

do $$
declare p int; f int; fl text;
begin
  select count(*) filter (where ok), count(*) filter (where not ok), coalesce(string_agg(msg, ' | ') filter (where not ok), 'none') into p, f, fl from t_results;
  raise exception 'LIVE_M58_RESULT passed=% failed=% failures=%', p, f, fl;
end $$;
