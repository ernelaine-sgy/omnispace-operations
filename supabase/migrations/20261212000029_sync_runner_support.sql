-- Milestone 6 / migration 29: the central side of the sync runner (D4, ADR 0008).
-- The runner is a Supabase Edge Function started by pg_cron every 5 minutes (System Documentation 22.5, 22.6). It pulls
-- each organization's gateway over HTTPS and hands every page to integration.load_page. Everything it does in this
-- database goes through the functions below, executed as omnispace_worker (the runner connects with the project's
-- server-side database URL and switches to that role for every statement; it never runs SQL as the owner).
-- Connection secrets: the organization's sync password is stored in Supabase Vault; only its Vault id is kept here.
-- The publishable key and the sync e-mail are not secrets and are stored in the connection row.

-- ---------------------------------------------------------------- connection configuration
alter table org.org_connection
  add column publishable_key   text check (publishable_key is null or publishable_key ~ '^(sb_publishable_[A-Za-z0-9_-]{10,200}|eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+)$'),
  add column sync_email        text check (sync_email is null or sync_email ~ '^[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9.-]{1,253}\.[A-Za-z]{2,63}$'),
  add column sync_requested_at timestamptz,          -- "Sync now" from the Data Integration screen
  add column last_error_code   text check (last_error_code is null or last_error_code ~ '^[A-Z][A-Z0-9_]{2,47}$'),
  add constraint org_connection_data_api_config check
    (not is_enabled or transport <> 'data_api' or (publishable_key is not null and sync_email is not null));

-- Super Admin, MFA, audited. Stores the password in Vault (new secret, or updates the existing one); the password is
-- never written to any table, log or audit row. Refuses secret / service_role keys.
create function api.admin_configure_connection(p_org_code text, p_endpoint text, p_publishable_key text,
                                               p_sync_email text, p_sync_password text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_org smallint; v_secret uuid; v_claims jsonb;
begin
  perform app.admin_gate();
  select org_key into v_org from org.organization where org_code = p_org_code;
  if not found then raise exception 'ORG_NOT_FOUND' using errcode = 'PT404'; end if;
  if coalesce(p_endpoint, '') !~ '^https://[a-z0-9]{20}\.supabase\.co$' then
    raise exception 'BAD_ENDPOINT: expected https://<project ref>.supabase.co' using errcode = 'PT400';
  end if;
  if coalesce(p_publishable_key, '') like 'sb_secret_%' then
    raise exception 'SECRET_KEY_REFUSED: use the publishable key; never share the secret key' using errcode = 'PT400';
  end if;
  if p_publishable_key like 'eyJ%' then
    begin
      v_claims := convert_from(decode(translate(split_part(p_publishable_key, '.', 2), '-_', '+/')
                    || repeat('=', (4 - length(split_part(p_publishable_key, '.', 2)) % 4) % 4), 'base64'), 'utf8')::jsonb;
    exception when others then v_claims := null;
    end;
    if v_claims is null or v_claims ->> 'role' is distinct from 'anon' then
      raise exception 'SECRET_KEY_REFUSED: only an anon (publishable) key is accepted' using errcode = 'PT400';
    end if;
  end if;
  if coalesce(p_publishable_key, '') !~ '^(sb_publishable_[A-Za-z0-9_-]{10,200}|eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+)$' then
    raise exception 'BAD_PUBLISHABLE_KEY' using errcode = 'PT400';
  end if;
  if coalesce(p_sync_email, '') !~ '^[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9.-]{1,253}\.[A-Za-z]{2,63}$' then
    raise exception 'BAD_SYNC_EMAIL' using errcode = 'PT400';
  end if;
  if p_sync_password is null or length(p_sync_password) < 16 then
    raise exception 'WEAK_SYNC_PASSWORD: at least 16 characters' using errcode = 'PT400';
  end if;
  select vault_secret_id into v_secret from org.org_connection where org_key = v_org for update;
  if v_secret is null then
    v_secret := vault.create_secret(p_sync_password, 'omnispace_sync_' || lower(p_org_code), 'OmniSpace sync password for ' || p_org_code);
  else
    perform vault.update_secret(v_secret, p_sync_password);
  end if;
  update org.org_connection set transport = 'data_api', endpoint = p_endpoint, publishable_key = p_publishable_key,
         sync_email = p_sync_email, vault_secret_id = v_secret, last_check_result = null, last_error_code = null
   where org_key = v_org;
  perform audit.write_event('connection.configured', 'org.org_connection', v_org::text, v_org, 'success',
    jsonb_build_object('endpoint', p_endpoint, 'sync_email', p_sync_email, 'password', 'stored in Vault (not logged)'));
end $$;

-- Super Admin, MFA, audited. Enabling also activates the organization's source system; disabling pauses it.
create function api.admin_set_connection_enabled(p_org_code text, p_enabled boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare v_org smallint;
begin
  perform app.admin_gate();
  select org_key into v_org from org.organization where org_code = p_org_code;
  if not found then raise exception 'ORG_NOT_FOUND' using errcode = 'PT404'; end if;
  update org.org_connection set is_enabled = p_enabled,
         status = case when p_enabled then (case when last_success_at is null then 'never_synced' else 'ok' end) else 'paused' end
   where org_key = v_org;
  update org.source_system set is_active = p_enabled where org_key = v_org;
  perform audit.write_event(case when p_enabled then 'connection.enabled' else 'connection.disabled' end,
    'org.org_connection', v_org::text, v_org, 'success', '{}'::jsonb);
end $$;

-- "Sync now": the next runner start treats the organization as due.
create function api.admin_request_sync(p_org_code text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_org smallint;
begin
  perform app.admin_gate();
  update org.org_connection c set sync_requested_at = now()
    from org.organization o where o.org_key = c.org_key and o.org_code = p_org_code and c.is_enabled
  returning c.org_key into v_org;
  if v_org is null then raise exception 'CONNECTION_NOT_ENABLED' using errcode = 'PT409'; end if;
  perform audit.write_event('connection.sync_requested', 'org.org_connection', v_org::text, v_org, 'success', '{}'::jsonb);
end $$;

-- ---------------------------------------------------------------- what the runner calls (worker only)
-- Organizations due for a run: enabled, an active source system, no batch already running, and either never synced,
-- past their schedule, or "Sync now" requested.
create function integration.due_connections(p_now timestamptz) returns table (org_key smallint, org_code text, source_system_key smallint)
language sql stable security definer set search_path = '' as $$
  select c.org_key, o.org_code, s.source_system_key
    from org.org_connection c
    join org.organization o on o.org_key = c.org_key
    join org.source_system s on s.org_key = c.org_key and s.is_active
   where c.is_enabled and c.transport = 'data_api'
     and not exists (select 1 from integration.sync_batch b where b.source_system_key = s.source_system_key and b.status in ('queued','running'))
     and (c.last_success_at is null or c.sync_requested_at is not null
          or c.last_success_at + make_interval(mins => c.schedule_minutes) <= p_now)
   order by c.org_key $$;

-- Connection details for one run, including the decrypted sync password. Only for an enabled data_api connection.
create function integration.connection_credentials(p_org_key smallint) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare c org.org_connection; v_pw text;
begin
  select * into c from org.org_connection where org_key = p_org_key;
  if not found or not c.is_enabled or c.transport <> 'data_api' then
    raise exception 'CONNECTION_NOT_ENABLED' using errcode = 'PT409';
  end if;
  select decrypted_secret into v_pw from vault.decrypted_secrets where id = c.vault_secret_id;
  if v_pw is null then raise exception 'SECRET_MISSING' using errcode = 'PT409'; end if;
  return jsonb_build_object('endpoint', c.endpoint, 'publishable_key', c.publishable_key, 'sync_email', c.sync_email,
                            'sync_password', v_pw);
end $$;

-- Record what the adapter's meta() reported. Refuses a run whose adapter reports another organization or contract.
create function integration.record_capability(p_org_key smallint, p_meta jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_code text;
begin
  select org_code into v_code from org.organization where org_key = p_org_key;
  if p_meta ->> 'organization_code' is distinct from v_code then
    raise exception 'ORG_CODE_MISMATCH: adapter reports %, connection is %', p_meta ->> 'organization_code', v_code using errcode = 'PT409';
  end if;
  if p_meta ->> 'contract_version' is distinct from '1.3' then
    raise exception 'CONTRACT_VERSION_UNSUPPORTED: %', p_meta ->> 'contract_version' using errcode = 'PT409';
  end if;
  insert into org.org_capability (org_key, contract_version, timezone, currency_code, order_time_precision, tax_basis, supports)
  values (p_org_key, p_meta ->> 'contract_version', p_meta ->> 'timezone', p_meta ->> 'currency_code',
          p_meta ->> 'order_time_precision', p_meta ->> 'tax_basis', p_meta -> 'supports');
  -- the entities to pull, in dependency order (returns need their sales lines; control totals reconcile the lines)
  return to_jsonb(array_remove(array[
    'products', 'order_lines',
    case when (p_meta -> 'supports' ->> 'returns')::boolean then 'returns' end,
    'control_totals',
    case when (p_meta -> 'supports' ->> 'expenses')::boolean then 'expenses' end,
    case when (p_meta -> 'supports' ->> 'targets')::boolean then 'targets' end,
    case when (p_meta -> 'supports' ->> 'inventory_history')::boolean then 'inventory_snapshots' end], null));
end $$;

-- How far each source system + entity has been COMPLETELY scanned (a whole window answered, rows or not). The M3
-- checkpoint only moves when a row arrives, so without this an entity with no data (or a run that stops inside empty
-- windows) would rescan the same empty windows from 2024 on every run and could never make progress.
create table integration.sync_watermark (
  source_system_key smallint not null references org.source_system (source_system_key) on delete restrict,
  entity            text not null check (integration.is_contract_entity(entity)),
  scanned_until     timestamptz not null,
  last_batch_id     uuid not null references integration.sync_batch (batch_id) on delete restrict,
  updated_at        timestamptz not null default now(),
  primary key (source_system_key, entity)
);
create index sync_watermark_last_batch_idx on integration.sync_watermark (last_batch_id);
alter table integration.sync_watermark enable row level security;
grant select on integration.sync_watermark to authenticated;
create policy sync_watermark_select on integration.sync_watermark for select to authenticated using ((select app.is_active()));

-- Where the next window starts: after the last row received (checkpoint cursor) or after the last completely
-- scanned window (watermark), whichever is later; for a first backfill, the start of dim_date (2024-01-01 Manila).
-- Starting at a watermark re-reads rows stamped exactly at it (inclusive); the loader makes that harmless.
create function integration.next_window(p_source_system_key smallint, p_entity text) returns jsonb
language sql stable security definer set search_path = '' as $$
  select case
    when c.cursor_updated_at is null and w.scanned_until is null then
      jsonb_build_object('since', '2023-12-31T16:00:00.000Z', 'after_key', null, 'first_run', true)
    when c.cursor_updated_at is null or w.scanned_until > c.cursor_updated_at then
      jsonb_build_object('since', to_char(w.scanned_until at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'), 'after_key', null, 'first_run', false)
    else
      jsonb_build_object('since', to_char(c.cursor_updated_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'), 'after_key', c.cursor_key, 'first_run', false)
    end
  from (select 1) one
  left join integration.sync_checkpoint c on c.source_system_key = p_source_system_key and c.entity = p_entity
  left join integration.sync_watermark w on w.source_system_key = p_source_system_key and w.entity = p_entity $$;

-- Open one batch (queued -> running) for one window.
create function integration.open_batch(p_org_key smallint, p_source_system_key smallint, p_entity text, p_run_type text,
                                       p_since timestamptz, p_after_key text, p_until timestamptz) returns uuid
language plpgsql security definer set search_path = '' as $$
declare b uuid;
begin
  insert into integration.sync_batch (org_key, source_system_key, entity, run_type, updated_since, after_key, updated_until)
  values (p_org_key, p_source_system_key, p_entity, p_run_type, p_since, p_after_key, p_until) returning batch_id into b;
  update integration.sync_batch set status = 'running', started_at = now() where batch_id = b;
  return b;
end $$;

-- After each page: the furthest cursor received. Never moves backwards inside a batch.
create function integration.record_cursor(p_batch_id uuid, p_updated_at timestamptz, p_key text) returns void
language plpgsql security definer set search_path = '' as $$
declare b integration.sync_batch;
begin
  select * into b from integration.sync_batch where batch_id = p_batch_id for update;
  if not found or b.status <> 'running' then raise exception 'BATCH_NOT_RUNNING' using errcode = 'PT409'; end if;
  if b.cursor_end_updated_at is not null
     and (p_updated_at, p_key collate "C") < (b.cursor_end_updated_at, b.cursor_end_key collate "C") then
    raise exception 'CURSOR_REGRESSION_IN_BATCH' using errcode = 'PT409';
  end if;
  update integration.sync_batch set cursor_end_updated_at = p_updated_at, cursor_end_key = p_key where batch_id = p_batch_id;
end $$;

-- Close a batch: failed (with a short code) or succeeded/partial; then advance the checkpoint unless it failed, and,
-- when the whole window was answered (p_window_complete), the watermark too. A run stopped by its budget inside a
-- window passes false: only the checkpoint (last row received) records its progress.
create function integration.finish_batch(p_batch_id uuid, p_failure_code text default null, p_window_complete boolean default true)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare b integration.sync_batch; v_cp text := null;
begin
  update integration.sync_batch
     set status = case when p_failure_code is not null then 'failed' when records_rejected > 0 then 'partial' else 'succeeded' end,
         failure_code = p_failure_code, records_processed = records_accepted, finished_at = now()
   where batch_id = p_batch_id and status = 'running'
  returning * into b;
  if b.batch_id is null then raise exception 'BATCH_NOT_RUNNING' using errcode = 'PT409'; end if;
  if b.status <> 'failed' then
    v_cp := integration.advance_checkpoint(p_batch_id);
    if p_window_complete then
      insert into integration.sync_watermark (source_system_key, entity, scanned_until, last_batch_id)
      values (b.source_system_key, b.entity, b.updated_until, b.batch_id)
      on conflict (source_system_key, entity) do update
        set scanned_until = greatest(integration.sync_watermark.scanned_until, excluded.scanned_until),
            last_batch_id = excluded.last_batch_id, updated_at = now();
    end if;
  end if;
  return jsonb_build_object('status', b.status, 'checkpoint', v_cp, 'window_complete', p_window_complete and b.status <> 'failed');
end $$;

-- End of a run for one organization: connection status and freshness. p_more_pending = the run stopped at its time
-- or page budget with work left (a long first backfill); the organization then stays due for the next runner start.
create function integration.finish_run(p_org_key smallint, p_ok boolean, p_error_code text default null,
                                       p_more_pending boolean default false) returns void
language plpgsql security definer set search_path = '' as $$
begin
  update org.org_connection
     set status = case when p_ok then 'ok' else 'failed' end,
         last_success_at = case when p_ok then now() else last_success_at end,
         last_check_at = now(), last_check_result = case when p_ok then 'ok' else 'failed' end,
         last_error_code = case when p_ok then null else p_error_code end,
         sync_requested_at = case when p_ok and p_more_pending then now() when p_ok then null else sync_requested_at end
   where org_key = p_org_key;
  insert into org.connection_check (org_key, result, detail)
  values (p_org_key, case when p_ok then 'ok' else 'failed' end, coalesce(p_error_code, case when p_more_pending then 'MORE_PENDING' end));
end $$;

-- Connections whose last success is older than two sync intervals are 'stale' (21.4 Data freshness).
create function integration.mark_stale(p_now timestamptz) returns int
language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  update org.org_connection set status = 'stale'
   where is_enabled and status = 'ok' and last_success_at < p_now - make_interval(mins => 2 * schedule_minutes);
  get diagnostics n = row_count; return n;
end $$;

do $$ declare f record; begin
  for f in select p.oid::regprocedure as sig from pg_proc p where p.pronamespace = 'integration'::regnamespace
           and p.proname in ('due_connections','connection_credentials','record_capability','next_window','open_batch',
                             'record_cursor','finish_batch','finish_run','mark_stale')
  loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    execute format('grant execute on function %s to omnispace_worker', f.sig);
  end loop;
end $$;
revoke all on function api.admin_configure_connection(text,text,text,text,text), api.admin_set_connection_enabled(text,boolean),
  api.admin_request_sync(text) from public, anon;
grant execute on function api.admin_configure_connection(text,text,text,text,text), api.admin_set_connection_enabled(text,boolean),
  api.admin_request_sync(text) to authenticated;

-- The runner (Edge Function) connects with the project's server-side database URL and runs every statement after
-- SET LOCAL ROLE omnispace_worker. That needs the connecting role to be a member of the worker role. The worker stays
-- NOLOGIN: nobody can sign in as it, and it has no password.
grant omnispace_worker to postgres;

select audit.write_event('migration.sync_runner_support', 'integration', null, null, 'success',
  '{"milestone":6,"runner":"Edge Function, every statement as omnispace_worker","secrets":"sync password in Vault only"}'::jsonb, 'system');
