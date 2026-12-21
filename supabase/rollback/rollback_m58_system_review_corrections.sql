-- Rollback of migration 58 (system review corrections). Restores every object as it was before migration 58:
-- app.admin_gate() without the two-step check (migration 47), api.admin_update_setting (migration 12), the CSV import
-- (migration 46), the automated target generator (migration 51, not run again) and the retired 'AUTO-' target rows.
-- api.log_export and api.log_report_run return to their migration 30 form where migration 30 is installed (its
-- report_run table exists) and are dropped where it is not (the live database). Audit events written while 58 was
-- installed stay in the append-only audit log.
begin;

do $$ begin
  if to_regclass('integration.retired_auto_target') is null then
    raise exception 'M58 is not installed here; nothing to roll back.';
  end if;
end $$;

-- 1. two-step gate and settings
create or replace function app.admin_gate() returns void
language plpgsql stable security definer set search_path = '' as $$
begin
  if (select auth.uid()) is null then
    raise exception 'UNAUTHENTICATED' using errcode = 'PT401';
  end if;
  if not app.has_role('super_admin') then
    raise exception 'FORBIDDEN' using errcode = 'PT403';
  end if;
end $$;
revoke all on function app.admin_gate() from public, anon, authenticated;

create or replace function api.admin_update_setting(p_key text, p_value jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare v_old jsonb;
begin
  perform app.admin_gate();
  if not app.validate_setting(p_key, p_value) then raise exception 'INVALID_SETTING' using errcode = 'PT400'; end if;
  select setting_value into v_old from app.system_settings where setting_key = p_key;
  insert into app.system_settings (setting_key, setting_value, updated_by) values (p_key, p_value, (select auth.uid()))
  on conflict (setting_key) do update set setting_value = excluded.setting_value, updated_by = excluded.updated_by;
  perform audit.write_event('setting.updated', 'app.system_settings', p_key, null, 'success',
                            jsonb_build_object('key', p_key, 'old', v_old, 'new', p_value));
end $$;
revoke all on function api.admin_update_setting(text, jsonb) from public, anon;
grant execute on function api.admin_update_setting(text, jsonb) to authenticated;

-- 2. audit helpers
drop function if exists api.log_workflow_dispatch(text, text, text);
do $outer$ begin
  if to_regclass('integration.report_run') is null then
    drop function if exists api.log_report_run(text, text, jsonb, integer, integer, text, text),
                            api.log_export(text, text, integer, text, jsonb);
  else
    execute $fn$create or replace function api.log_report_run(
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
end $$;$fn$;
    execute $fn$create or replace function api.log_export(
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
end $$;$fn$;
    revoke all on function api.log_report_run(text, text, jsonb, integer, integer, text, text),
      api.log_export(text, text, integer, text, jsonb) from public, anon;
    grant execute on function api.log_report_run(text, text, jsonb, integer, integer, text, text),
      api.log_export(text, text, integer, text, jsonb) to authenticated;
  end if;
end $outer$;

-- 3. CSV import
create or replace function api.admin_import_csv_rows(
  p_org_code text,
  p_entity text,
  p_rows jsonb,
  p_idempotency_key text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_org smallint;
  v_sys smallint;
  v_existing uuid;
  v_batch uuid;
  v_res jsonb;
begin
  perform app.admin_gate();
  if p_entity not in ('products','order_lines','returns','expenses','targets','inventory_snapshots') then
    raise exception 'INVALID_ENTITY' using errcode = 'PT400';
  end if;
  if p_rows is null or jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then
    raise exception 'EMPTY_ROWS' using errcode = 'PT400';
  end if;
  if p_idempotency_key is null or length(btrim(p_idempotency_key)) < 8 then
    raise exception 'IDEMPOTENCY_KEY_REQUIRED' using errcode = 'PT400';
  end if;

  select org_key into v_org from org.organization where org_code = upper(btrim(p_org_code));
  if v_org is null then raise exception 'ORG_NOT_FOUND' using errcode = 'PT404'; end if;

  select source_system_key into v_sys from org.source_system where org_key = v_org order by source_system_key limit 1;
  if v_sys is null then raise exception 'SOURCE_SYSTEM_NOT_FOUND' using errcode = 'PT404'; end if;

  select batch_id into v_existing
    from integration.sync_batch
   where source_system_key = v_sys and entity = p_entity and idempotency_key = btrim(p_idempotency_key)
     and status in ('succeeded', 'partial');
  if v_existing is not null then
    return jsonb_build_object('duplicate', true, 'batch_id', v_existing);
  end if;

  insert into integration.sync_batch (org_key, source_system_key, entity, run_type, status, updated_since, updated_until, idempotency_key)
  values (v_org, v_sys, p_entity, 'manual', 'running', now() - interval '365 days', now(), btrim(p_idempotency_key))
  returning batch_id into v_batch;

  v_res := integration.load_page(v_batch, p_rows);

  update integration.sync_batch
     set status = case when coalesce((v_res ->> 'rejected')::int, 0) > 0 then 'partial' else 'succeeded' end,
         finished_at = now(),
         rows_fetched = jsonb_array_length(p_rows),
         rows_loaded = coalesce((v_res ->> 'loaded')::int, 0),
         rows_rejected = coalesce((v_res ->> 'rejected')::int, 0)
   where batch_id = v_batch;

  perform reporting.refresh_changed();
  perform audit.write_event('integration.csv_imported', 'integration.sync_batch', v_batch::text, v_org, 'success',
                            jsonb_build_object('entity', p_entity, 'rows', jsonb_array_length(p_rows)));

  return jsonb_build_object('duplicate', false, 'batch_id', v_batch, 'result', v_res);
end $$;

revoke all on function api.admin_import_csv_rows(text, text, jsonb, text) from public, anon;
grant execute on function api.admin_import_csv_rows(text, text, jsonb, text) to authenticated;

-- 4. automated targets (the function is restored but not run)
create or replace function integration.generate_automated_targets(p_growth_pct numeric default 5.0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_today date := (now() at time zone 'Asia/Manila')::date;
  v_months date[] := array[
    date_trunc('month', v_today)::date,
    (date_trunc('month', v_today) - interval '1 month')::date
  ];
  v_m date;
  v_month_key int;
  v_days_in_month int;
  v_org record;
  v_avg_daily numeric;
  v_target numeric;
  v_batch_id uuid;
  v_created int := 0;
begin
  foreach v_m in array v_months loop
    v_month_key := to_char(v_m, 'YYYYMM')::int * 100 + 1;
    v_days_in_month := extract(day from (date_trunc('month', v_m) + interval '1 month - 1 day'))::int;

    -- Ensure date_key exists in dim_date
    if not exists (select 1 from core.dim_date where date_key = v_month_key) then
      continue;
    end if;

    for v_org in
      select o.org_key, o.org_code, s.source_system_key
      from org.organization o
      join org.source_system s on s.org_key = o.org_key
      where o.registry_status <> 'pending'
    loop
      -- Skip if a target already exists for this org & month
      if exists (
        select 1 from core.fact_targets t
        where t.org_key = v_org.org_key
          and t.target_month_key = v_month_key
          and t.metric = 'net_sales'
      ) then
        continue;
      end if;

      -- Average daily net sales from up to 30 most recent active sales days for this org
      select avg(sub.net_sales_php)
      into v_avg_daily
      from (
        select k.net_sales_php
        from reporting.v_daily_kpis k
        where k.org_key = v_org.org_key
          and k.full_date <= (date_trunc('month', v_m) + interval '1 month - 1 day')::date
          and k.orders > 0
        order by k.full_date desc
        limit 30
      ) sub;

      if v_avg_daily is null or v_avg_daily <= 0 then
        continue;
      end if;

      v_target := greatest(1000.00, round((v_avg_daily * v_days_in_month * (1.0 + coalesce(p_growth_pct, 5.0) / 100.0)) / 1000.0) * 1000.0);

      insert into integration.sync_batch (
        batch_id, org_key, source_system_key, entity, run_type, status,
        idempotency_key, updated_since, updated_until,
        records_received, records_accepted, records_rejected, records_processed
      ) values (
        gen_random_uuid(), v_org.org_key, v_org.source_system_key, 'targets', 'manual', 'queued',
        'auto-target-' || v_org.org_code || '-' || to_char(v_m, 'YYYYMM') || '-' || extract(epoch from now())::bigint::text,
        now() - interval '1 second', now(),
        0, 0, 0, 0
      )
      returning batch_id into v_batch_id;

      update integration.sync_batch
         set status = 'running', started_at = now()
       where batch_id = v_batch_id;

      update integration.sync_batch
         set status = 'succeeded', finished_at = now(),
             records_received = 1, records_accepted = 1, records_rejected = 0, records_processed = 1
       where batch_id = v_batch_id;

      insert into core.fact_targets (
        org_key, target_month_key, metric, source_target_id,
        target_amount, currency_code, fx_rate_to_php, source_updated_at, batch_id
      ) values (
        v_org.org_key, v_month_key, 'net_sales', 'AUTO-' || to_char(v_m, 'YYYYMM'),
        v_target, 'PHP', 1.0, now(), v_batch_id
      )
      on conflict (org_key, target_month_key, metric) do nothing;

      v_created := v_created + 1;
    end loop;
  end loop;

  return jsonb_build_object('ok', true, 'targets_created', v_created);
end $$;

revoke all on function integration.generate_automated_targets(numeric) from public, anon, authenticated;
grant execute on function integration.generate_automated_targets(numeric) to omnispace_worker;

insert into core.fact_targets (org_key, target_month_key, metric, source_target_id, target_amount, currency_code,
                               fx_rate_to_php, source_updated_at, batch_id, loaded_at, data_label)
select org_key, target_month_key, metric, source_target_id, target_amount, currency_code, fx_rate_to_php,
       source_updated_at, batch_id, loaded_at, data_label
  from integration.retired_auto_target
on conflict do nothing;
drop table integration.retired_auto_target;

select audit.write_event('migration.rollback_m58_system_review_corrections', 'migration', '58', null, 'success', '{}'::jsonb, 'system');
commit;
