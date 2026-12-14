-- Milestone 7 / migration 30: Super Admin inbound/outbound monitoring, egress auditing (FR-28, FR-29),
-- and central warehouse control RPCs. Purely central DB objects; zero dependency on org source schemas.
-- NOTE: Not yet executed against PostgreSQL in this Windows environment (awaiting local/CI psql verification).

-- ---------------------------------------------------------------- 1. Expose profile preferences in api.whoami()
create or replace function api.whoami() returns jsonb
language sql stable security definer set search_path = '' as $$
  select case
    when (select auth.uid()) is null then jsonb_build_object('authenticated', false)
    else coalesce(
      (select jsonb_build_object(
         'authenticated', true,
         'user_id', p.id,
         'role', p.role,
         'is_active', (p.is_active and p.archived_at is null),
         'aal', coalesce((select auth.jwt()) ->> 'aal', ''),
         'full_name', p.full_name,
         'preferences', jsonb_build_object(
           'display_currency', p.display_currency,
           'theme', p.theme,
           'timezone', p.timezone,
           'default_date_range', p.default_date_range
         )
       ) from app.profiles p where p.id = (select auth.uid())),
      jsonb_build_object('authenticated', true, 'user_id', (select auth.uid()), 'role', null, 'is_active', false))
  end $$;

-- ---------------------------------------------------------------- 2. Missing read views over existing central tables
create or replace view api.v_system_settings with (security_invoker = true) as
  select setting_key, setting_value, updated_by, updated_at
  from app.system_settings;

create or replace view api.v_connection_checks with (security_invoker = true) as
  select c.id, c.org_key, o.org_code, c.checked_at, c.result, c.detail, c.latency_ms
  from org.connection_check c
  join org.organization o on o.org_key = c.org_key;

create or replace view api.v_org_capabilities with (security_invoker = true) as
  select cap.org_key, o.org_code, cap.captured_at, cap.contract_version, cap.timezone,
         cap.currency_code, cap.order_time_precision, cap.tax_basis, cap.supports
  from org.org_capability cap
  join org.organization o on o.org_key = cap.org_key;

create or replace view api.v_raw_records with (security_invoker = true) as
  select r.raw_id, r.batch_id, r.org_key, o.org_code, r.entity, r.source_id,
         r.source_updated_at, r.payload, r.status, r.reject_reasons, r.received_at
  from integration.raw_record r
  join org.organization o on o.org_key = r.org_key;

create or replace view api.v_fx_rates with (security_invoker = true) as
  select rate_date, currency_code, php_per_unit, source, updated_at
  from core.fx_rate;

create or replace view api.v_adjustments with (security_invoker = true) as
  select a.adjustment_id, a.org_key, o.org_code, a.date_key, d.full_date,
         a.measure, a.amount_php, a.reason, a.created_by, a.created_at
  from core.fact_adjustment a
  join org.organization o on o.org_key = a.org_key
  join core.dim_date d on d.date_key = a.date_key;

grant select on api.v_system_settings, api.v_connection_checks, api.v_org_capabilities,
  api.v_raw_records, api.v_fx_rates, api.v_adjustments to authenticated;

-- ---------------------------------------------------------------- 3. Outbound Egress & Report Run Ledger (FR-28, FR-29)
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

-- ---------------------------------------------------------------- 4. Super Admin ETL & Warehouse Control RPCs
create or replace function api.admin_trigger_backfill(
  p_org_code text,
  p_entity text,
  p_updated_since timestamptz,
  p_updated_until timestamptz
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_org smallint; v_status text; v_sys smallint; v_batch uuid;
begin
  perform app.admin_gate();
  select org_key, registry_status into v_org, v_status from org.organization where org_code = p_org_code;
  if not found then raise exception 'ORG_NOT_FOUND' using errcode = 'PT404'; end if;
  if v_status = 'pending' then raise exception 'ORG_PENDING' using errcode = 'PT409'; end if;
  if not integration.is_contract_entity(p_entity) then raise exception 'INVALID_ENTITY' using errcode = 'PT400'; end if;
  if p_updated_until is null or p_updated_since is null or p_updated_until <= p_updated_since then
    raise exception 'BAD_DATE_RANGE' using errcode = 'PT400';
  end if;

  select source_system_key into v_sys from org.source_system where org_key = v_org and is_active limit 1;
  if not found then raise exception 'SOURCE_SYSTEM_NOT_ACTIVE' using errcode = 'PT409'; end if;

  insert into integration.sync_batch (
    org_key, source_system_key, entity, run_type, status, requested_by, updated_since, updated_until
  ) values (
    v_org, v_sys, p_entity, 'backfill', 'queued', (select auth.uid()), p_updated_since, p_updated_until
  )
  returning batch_id into v_batch;

  perform audit.write_event(
    'batch.backfill_requested',
    'integration.sync_batch',
    v_batch::text,
    v_org,
    'success',
    jsonb_build_object('entity', p_entity, 'updated_since', p_updated_since, 'updated_until', p_updated_until)
  );
  return v_batch;
end $$;

create or replace function api.admin_cancel_batch(p_batch_id uuid, p_reason text default null)
returns boolean
language plpgsql security definer set search_path = '' as $$
declare v_org smallint; v_status text;
begin
  perform app.admin_gate();
  select org_key, status into v_org, v_status from integration.sync_batch where batch_id = p_batch_id for update;
  if not found then raise exception 'BATCH_NOT_FOUND' using errcode = 'PT404'; end if;
  if v_status not in ('queued', 'running') then return false; end if;

  update integration.sync_batch
     set status = 'cancelled',
         finished_at = now(),
         failure_code = 'CANCELLED_BY_ADMIN'
   where batch_id = p_batch_id;

  insert into integration.sync_log (batch_id, org_key, level, event, message)
  values (p_batch_id, v_org, 'warning', 'batch.cancelled', left(coalesce(nullif(btrim(p_reason), ''), 'Cancelled by Super Admin'), 500));

  perform audit.write_event('batch.cancelled', 'integration.sync_batch', p_batch_id::text, v_org, 'success',
    jsonb_build_object('previous_status', v_status, 'reason', coalesce(p_reason, '')));
  return true;
end $$;

create or replace function api.admin_upsert_fx_rate(
  p_rate_date date,
  p_currency_code char(3),
  p_php_per_unit numeric,
  p_source text default 'manual'
) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform app.admin_gate();
  if p_currency_code is null or upper(btrim(p_currency_code)) = 'PHP' or upper(btrim(p_currency_code)) !~ '^[A-Z]{3}$' then
    raise exception 'INVALID_CURRENCY' using errcode = 'PT400';
  end if;
  if p_php_per_unit is null or p_php_per_unit <= 0 then
    raise exception 'INVALID_FX_RATE' using errcode = 'PT400';
  end if;
  if p_source not in ('manual','imported','placeholder') then
    raise exception 'INVALID_FX_SOURCE' using errcode = 'PT400';
  end if;

  insert into core.fx_rate (rate_date, currency_code, php_per_unit, source)
  values (p_rate_date, upper(btrim(p_currency_code)), p_php_per_unit, p_source)
  on conflict (currency_code, rate_date) do update
    set php_per_unit = excluded.php_per_unit,
        source = excluded.source,
        updated_at = now();

  perform audit.write_event('fx_rate.upserted', 'core.fx_rate', upper(btrim(p_currency_code)) || ':' || p_rate_date::text,
    null, 'success', jsonb_build_object('php_per_unit', p_php_per_unit, 'source', p_source));
end $$;

create or replace function api.admin_create_adjustment(
  p_org_code text,
  p_full_date date,
  p_measure text,
  p_amount_php numeric,
  p_reason text
) returns bigint
language plpgsql security definer set search_path = '' as $$
declare v_org smallint; v_date_key int; v_adj_id bigint;
begin
  perform app.admin_gate();
  select org_key into v_org from org.organization where org_code = p_org_code;
  if not found then raise exception 'ORG_NOT_FOUND' using errcode = 'PT404'; end if;
  if p_measure not in ('net_sales','discount','tax','shipping','cogs','expense','refund') then
    raise exception 'INVALID_MEASURE' using errcode = 'PT400';
  end if;
  if p_amount_php is null or p_amount_php = 0 then
    raise exception 'INVALID_AMOUNT' using errcode = 'PT400';
  end if;
  if p_reason is null or length(btrim(p_reason)) < 5 then
    raise exception 'REASON_REQUIRED' using errcode = 'PT400';
  end if;

  v_date_key := integration._date_key(p_full_date);
  insert into core.fact_adjustment (org_key, date_key, measure, amount_php, reason, created_by)
  values (v_org, v_date_key, p_measure, p_amount_php, btrim(p_reason), (select auth.uid()))
  returning adjustment_id into v_adj_id;

  perform audit.write_event('adjustment.created', 'core.fact_adjustment', v_adj_id::text, v_org, 'success',
    jsonb_build_object('date', p_full_date, 'measure', p_measure, 'amount_php', p_amount_php, 'reason', btrim(p_reason)));
  return v_adj_id;
end $$;

revoke all on function api.admin_trigger_backfill(text, text, timestamptz, timestamptz),
  api.admin_cancel_batch(uuid, text),
  api.admin_upsert_fx_rate(date, char(3), numeric, text),
  api.admin_create_adjustment(text, date, text, numeric, text) from public, anon;
grant execute on function api.admin_trigger_backfill(text, text, timestamptz, timestamptz),
  api.admin_cancel_batch(uuid, text),
  api.admin_upsert_fx_rate(date, char(3), numeric, text),
  api.admin_create_adjustment(text, date, text, numeric, text) to authenticated;

select audit.write_event('migration.monitoring_egress', 'api', null, null, 'success',
  '{"milestone":7,"scope":"inbound/outbound monitoring views, report_run ledger, backfill/cancel/fx/adjustment RPCs"}'::jsonb,
  'system');
