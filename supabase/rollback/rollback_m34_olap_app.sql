-- ROLLBACK for migration 34 (report catalog, report run history, CSV export audit, stock coverage).
-- Returns the database to its exact post-migration-33 definition (proved by scripts/test_rollback.sh m34), including
-- migration 30's own export log and report-run ledger, which migration 34 replaced.
-- Effect on data: drops the report run history. Audit entries already written (export.csv, report.run) are KEPT,
-- because the audit log is append-only. Migration 30's ledger comes back empty. Warehouse and reporting data are untouched.
begin;

do $$ begin
  if to_regprocedure('api.log_export(text,int,jsonb,text)') is null then
    raise exception 'Migration 34 is not installed here; nothing to roll back.';
  end if;
end $$;

drop function if exists api.stock_coverage(text, jsonb, int);
drop function if exists api.log_export(text, int, jsonb, text);
drop function if exists api.report_run_finish(uuid, text, int, text);
drop function if exists api.report_run_start(text, text, date, date, text);
drop view if exists reporting.v_stock_coverage;
drop view if exists api.v_report_runs;
drop view if exists api.v_report_catalog;
drop table if exists app.report_run;
drop table if exists app.report_catalog;

-- migration 30's export log and run ledger, exactly as migration 30 created them
create table integration.report_run (
  run_id          bigint generated always as identity primary key,
  occurred_at     timestamptz not null default now(),
  user_id         uuid not null,
  role            text not null,
  report_key      text not null check (length(btrim(report_key)) between 1 and 120),
  report_title    text not null check (length(btrim(report_title)) between 1 and 200),
  source_mode     text not null default 'warehouse' check (source_mode in ('warehouse','demo')),
  request_payload jsonb not null default '{}'::jsonb check (jsonb_typeof(request_payload) = 'object'),
  row_count       integer not null default 0 check (row_count >= 0),
  duration_ms     integer check (duration_ms is null or duration_ms >= 0),
  status          text not null default 'success' check (status in ('success','error','blocked')),
  error_code      text
);
create index report_run_time_idx on integration.report_run (occurred_at desc);
create index report_run_user_idx on integration.report_run (user_id, occurred_at desc);

create trigger trg_report_run_append_only before update or delete or truncate on integration.report_run
  for each statement execute function integration.block_mutation();

alter table integration.report_run enable row level security;
grant select on integration.report_run to authenticated;
create policy report_run_select on integration.report_run for select to authenticated
  using ((select app.has_role('super_admin')) or ((select app.is_active()) and user_id = (select auth.uid())));

create or replace view api.v_report_runs with (security_invoker = true) as
  select r.run_id, r.occurred_at, r.user_id, p.full_name as user_name, r.role,
         r.report_key, r.report_title, r.source_mode, r.request_payload,
         r.row_count, r.duration_ms, r.status, r.error_code
  from integration.report_run r
  left join app.profiles p on p.id = r.user_id;
grant select on api.v_report_runs to authenticated;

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
declare v_role text; v_run_id bigint;
begin
  if not app.is_active() then raise exception 'FORBIDDEN' using errcode = 'PT403'; end if;
  select role into v_role from app.profiles where id = (select auth.uid());
  insert into integration.report_run (
    user_id, role, report_key, report_title, source_mode, request_payload,
    row_count, duration_ms, status, error_code
  ) values (
    (select auth.uid()), coalesce(v_role, 'executive'),
    left(btrim(coalesce(p_report_key, 'olap_query')), 120),
    left(btrim(coalesce(p_report_title, 'OLAP Query')), 200),
    'warehouse',
    coalesce(p_request_payload, '{}'::jsonb),
    greatest(0, coalesce(p_row_count, 0)),
    case when p_duration_ms is not null and p_duration_ms >= 0 then p_duration_ms else null end,
    case when p_status in ('success','error','blocked') then p_status else 'success' end,
    left(nullif(btrim(coalesce(p_error_code, '')), ''), 120)
  )
  returning run_id into v_run_id;
  return v_run_id;
end $$;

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
    'export.' || left(lower(regexp_replace(coalesce(p_format, 'csv'), '[^a-z0-9_]', '', 'g')), 16),
    left(btrim(coalesce(p_screen, 'olap_explorer')), 80),
    null,
    null,
    'success',
    jsonb_build_object(
      'row_count', greatest(0, coalesce(p_row_count, 0)),
      'currency', left(coalesce(p_currency, 'PHP'), 8),
      'export_row_limit', v_limit
    ) || coalesce(p_details, '{}'::jsonb)
  );
  return jsonb_build_object('logged', true, 'export_row_limit', v_limit);
end $$;

revoke all on function api.log_report_run(text, text, jsonb, integer, integer, text, text),
  api.log_export(text, text, integer, text, jsonb) from public, anon;
grant execute on function api.log_report_run(text, text, jsonb, integer, integer, text, text),
  api.log_export(text, text, integer, text, jsonb) to authenticated;

select audit.write_event('migration.rollback_m34_olap_app', 'app', null, null, 'success',
  '{"rolled_back":["20261212000034"],"restored":"migration 30 export log and run ledger","data":"report run history dropped; audit entries kept"}'::jsonb, 'system');
commit;
