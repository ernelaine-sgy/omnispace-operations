-- Migration 58: corrections from the system review (Dec 2026), Phase 1 items that are not financial KPIs.
-- The financial KPIs (net sales, AOV, N/A for figures a store does not send, approved targets) are migration 57.
--
-- 1. Two-step verification for Super Admin writes can be switched on again (review G-01). app.admin_gate() reads the
--    require_admin_mfa setting again and refuses an aal1 session while it is true. The setting itself is NOT changed
--    here: it stays as migration 47 left it (false), so nobody is locked out. A Super Admin turns it on in Settings
--    after enrolling an authenticator app, and only from a verified (aal2) session, so the switch cannot lock out the
--    person who flips it.
-- 2. Exports, report runs and workflow dispatches are written to the audit log (review G-02, G-04). api.log_export
--    and api.log_report_run write audit events (they no longer need migration 30's report_run table, which the live
--    database never received), and api.log_workflow_dispatch records each GitHub Actions run a Super Admin starts.
-- 3. The CSV import of business facts is removed (review G-03): sales, returns, expenses, targets and stock come only
--    from each organization's own system through the loader, so central figures always match the source books.
-- 4. System-generated targets are retired (review F-02). integration.generate_automated_targets (net sales +5% over
--    the store's own average) is dropped, and the rows it wrote (source_target_id 'AUTO-…') are moved out of
--    core.fact_targets into integration.retired_auto_target, so no screen, target view or Action Center rule reads
--    them as targets. Approved targets are entered by Super Admins (migration 57) or sent by the organization.
-- Rollback: supabase/rollback/rollback_m58_system_review_corrections.sql restores every object and the retired rows.

-- ---------------------------------------------------------------- 1. two-step verification gate
create or replace function app.admin_gate() returns void
language plpgsql stable security definer set search_path = '' as $$
declare v_mfa boolean;
begin
  if (select auth.uid()) is null then raise exception 'UNAUTHENTICATED' using errcode = 'PT401'; end if;
  if not app.has_role('super_admin') then raise exception 'FORBIDDEN' using errcode = 'PT403'; end if;
  -- A missing setting means "required" (fail closed); migration 47 left it false, so nothing changes until a Super
  -- Admin switches it on.
  select coalesce((setting_value #>> '{}')::boolean, true) into v_mfa from app.system_settings where setting_key = 'require_admin_mfa';
  if coalesce(v_mfa, true) and coalesce((select auth.jwt()) ->> 'aal', '') <> 'aal2' then
    raise exception 'MFA_REQUIRED' using errcode = 'PT403';
  end if;
end $$;
revoke all on function app.admin_gate() from public, anon, authenticated;

-- Switching two-step verification on is only accepted from a verified (aal2) session, so the Super Admin who turns
-- it on has already enrolled an authenticator app and cannot lock themselves out.
create or replace function api.admin_update_setting(p_key text, p_value jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare v_old jsonb;
begin
  perform app.admin_gate();
  if not app.validate_setting(p_key, p_value) then raise exception 'INVALID_SETTING' using errcode = 'PT400'; end if;
  if p_key = 'require_admin_mfa' and p_value = 'true'::jsonb
     and coalesce((select auth.jwt()) ->> 'aal', '') <> 'aal2' then
    raise exception 'MFA_ENROL_FIRST' using errcode = 'PT403';
  end if;
  select setting_value into v_old from app.system_settings where setting_key = p_key;
  insert into app.system_settings (setting_key, setting_value, updated_by) values (p_key, p_value, (select auth.uid()))
  on conflict (setting_key) do update set setting_value = excluded.setting_value, updated_by = excluded.updated_by;
  perform audit.write_event('setting.updated', 'app.system_settings', p_key, null, 'success',
                            jsonb_build_object('key', p_key, 'old', v_old, 'new', p_value));
end $$;
revoke all on function api.admin_update_setting(text, jsonb) from public, anon;
grant execute on function api.admin_update_setting(text, jsonb) to authenticated;

-- ---------------------------------------------------------------- 2. audit of exports, report runs and dispatches
-- Every export (CSV download) by any active user: who, which screen, how many rows.
create or replace function api.log_export(
  p_screen text,
  p_format text default 'csv',
  p_row_count integer default 0,
  p_currency text default 'PHP',
  p_details jsonb default '{}'::jsonb
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_limit integer;
begin
  if not app.is_active() then raise exception 'FORBIDDEN' using errcode = 'PT403'; end if;
  select coalesce((setting_value #>> '{}')::integer, 20000) into v_limit
    from app.system_settings where setting_key = 'export_row_limit';
  perform audit.write_event(
    'export.' || coalesce(nullif(left(lower(regexp_replace(coalesce(p_format, 'csv'), '[^a-zA-Z0-9_]', '', 'g')), 16), ''), 'csv'),
    left(btrim(coalesce(nullif(btrim(p_screen), ''), 'unknown_screen')), 80),
    null, null, 'success',
    jsonb_build_object(
      'row_count', greatest(0, coalesce(p_row_count, 0)),
      'currency', left(coalesce(p_currency, 'PHP'), 8),
      'export_row_limit', v_limit
    ) || case when jsonb_typeof(p_details) = 'object' then p_details else '{}'::jsonb end
  );
  return jsonb_build_object('logged', true, 'export_row_limit', v_limit);
end $$;

-- Every ready report a user runs (OLAP Explorer → Report Center).
create or replace function api.log_report_run(
  p_report_key text,
  p_report_title text,
  p_request_payload jsonb default '{}'::jsonb,
  p_row_count integer default 0,
  p_duration_ms integer default null,
  p_status text default 'success',
  p_error_code text default null
) returns bigint
language plpgsql security definer set search_path = '' as $$
begin
  if not app.is_active() then raise exception 'FORBIDDEN' using errcode = 'PT403'; end if;
  perform audit.write_event(
    'report.run',
    left(btrim(coalesce(nullif(btrim(p_report_key), ''), 'olap_query')), 80),
    null, null,
    case when p_status in ('error', 'blocked') then 'failed' else 'success' end,
    jsonb_build_object(
      'status', case when p_status in ('success', 'error', 'blocked') then p_status else 'success' end,
      'report_title', left(btrim(coalesce(p_report_title, 'OLAP Query')), 200),
      'row_count', greatest(0, coalesce(p_row_count, 0)),
      'duration_ms', case when p_duration_ms >= 0 then p_duration_ms end,
      'error_code', left(nullif(btrim(coalesce(p_error_code, '')), ''), 120),
      'request', case when jsonb_typeof(p_request_payload) = 'object' then p_request_payload else '{}'::jsonb end
    )
  );
  return 0;
end $$;

-- Every GitHub Actions workflow a Super Admin starts from Data Integration → Automation Workflows. The app's server
-- route calls this with the Super Admin's own session after GitHub accepts (or refuses) the dispatch.
create or replace function api.log_workflow_dispatch(p_workflow text, p_ref text, p_result text default 'success')
returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform app.admin_gate();
  if p_workflow is null or p_workflow !~ '^[a-z0-9][a-z0-9._-]{0,80}\.ya?ml$' then
    raise exception 'INVALID_WORKFLOW' using errcode = 'PT400';
  end if;
  perform audit.write_event(
    'workflow.dispatched', 'github.workflow', p_workflow, null,
    case when p_result = 'success' then 'success' else 'failed' end,
    jsonb_build_object('ref', left(coalesce(p_ref, ''), 100)));
end $$;

revoke all on function api.log_report_run(text, text, jsonb, integer, integer, text, text),
  api.log_export(text, text, integer, text, jsonb),
  api.log_workflow_dispatch(text, text, text) from public, anon;
grant execute on function api.log_report_run(text, text, jsonb, integer, integer, text, text),
  api.log_export(text, text, integer, text, jsonb),
  api.log_workflow_dispatch(text, text, text) to authenticated;

-- ---------------------------------------------------------------- 3. no CSV import of business facts
drop function if exists api.admin_import_csv_rows(text, text, jsonb, text);

-- ---------------------------------------------------------------- 4. retire system-generated targets
drop function if exists integration.generate_automated_targets(numeric);

create table integration.retired_auto_target (
  org_key           smallint not null,
  target_month_key  int not null,
  metric            text not null,
  source_target_id  text collate "C" not null,
  target_amount     numeric(16,2) not null,
  currency_code     char(3) not null,
  fx_rate_to_php    numeric(18,6) not null,
  source_updated_at timestamptz not null,
  batch_id          uuid not null,
  loaded_at         timestamptz not null,
  data_label        text,
  retired_at        timestamptz not null default now(),
  primary key (org_key, target_month_key, metric)
);
comment on table integration.retired_auto_target is
  'Targets the system generated from its own sales (migration 51), moved out of core.fact_targets by migration 58 so '
  'they are never read as management targets. Kept only so the rollback can restore them.';
-- Only Super Admins can read the retired rows (for reference); they are never used in any figure.
alter table integration.retired_auto_target enable row level security;
revoke all on integration.retired_auto_target from public, anon;
grant select on integration.retired_auto_target to authenticated;
create policy retired_auto_target_select on integration.retired_auto_target for select to authenticated
  using ((select app.has_role('super_admin')));

insert into integration.retired_auto_target (org_key, target_month_key, metric, source_target_id, target_amount,
                                             currency_code, fx_rate_to_php, source_updated_at, batch_id, loaded_at, data_label)
select org_key, target_month_key, metric, source_target_id, target_amount, currency_code, fx_rate_to_php,
       source_updated_at, batch_id, loaded_at, data_label
  from core.fact_targets where source_target_id like 'AUTO-%';
delete from core.fact_targets where source_target_id like 'AUTO-%';

select audit.write_event('migration.system_review_corrections', 'migration', '58', null, 'success',
  jsonb_build_object('retired_auto_targets', (select count(*) from integration.retired_auto_target),
                     'csv_fact_import', 'removed', 'admin_mfa_gate', 'restored (setting unchanged)'),
  'system');
