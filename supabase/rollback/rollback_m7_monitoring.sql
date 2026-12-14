-- Rollback for Milestone 7 / migration 30 (central monitoring & egress).
drop function if exists api.admin_create_adjustment(text, date, text, numeric, text);
drop function if exists api.admin_upsert_fx_rate(date, char(3), numeric, text);
drop function if exists api.admin_cancel_batch(uuid, text);
drop function if exists api.admin_trigger_backfill(text, text, timestamptz, timestamptz);
drop function if exists api.log_export(text, text, integer, text, jsonb);
drop function if exists api.log_report_run(text, text, jsonb, integer, integer, text, text);

drop view if exists api.v_report_runs;
drop table if exists integration.report_run;

drop view if exists api.v_adjustments;
drop view if exists api.v_fx_rates;
drop view if exists api.v_raw_records;
drop view if exists api.v_org_capabilities;
drop view if exists api.v_connection_checks;
drop view if exists api.v_system_settings;

-- Restore migration 12 api.whoami() definition if needed.
create or replace function api.whoami() returns jsonb
language sql stable security definer set search_path = '' as $$
  select case
    when (select auth.uid()) is null then jsonb_build_object('authenticated', false)
    else coalesce(
      (select jsonb_build_object('authenticated', true, 'user_id', p.id, 'role', p.role,
                                 'is_active', (p.is_active and p.archived_at is null),
                                 'aal', coalesce((select auth.jwt()) ->> 'aal', ''))
         from app.profiles p where p.id = (select auth.uid())),
      jsonb_build_object('authenticated', true, 'user_id', (select auth.uid()), 'role', null, 'is_active', false))
  end $$;
