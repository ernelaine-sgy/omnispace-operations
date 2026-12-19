-- Migration 35: a store can push its changed records the moment they commit, and open pages refresh on their own.
--
-- Until now a store's change reached the central warehouse only through the hourly chain: the GitHub Actions loader
-- pulls the store's gateway into omnispace_wh, then the bridge copies omnispace_wh into core.*. This adds a second,
-- fast lane next to it (the hourly chain stays as it is and keeps checking everything):
--
--   store database --(after commit, pg_net)--> POST /rest/v1/rpc/receive_store_push (schema api, role anon)
--        { "payload": "<JSON text>", "signature": "t=<unix seconds>,v1=<hex HMAC-SHA256 of '<t>.<payload>'>" }
--
-- The payload holds contract v1.3 records exactly as the store's own gateway would serve them, grouped by entity:
--   {"org":"ZPU","contract_version":"1.3","sent_at":"...","entities":{"products":[...],"inventory_snapshots":[...],
--    "order_lines":[...],"returns":[...],"expenses":[...],"control_totals":[...]}}
--
-- Each entity goes through the same path as every other load: integration.open_batch (run type 'push'),
-- integration.load_page (contract validation, quarantine, newer-wins corrections in integration._apply, tombstones),
-- integration.finish_batch without moving the scan watermark. Then reporting.refresh_changed() updates the daily
-- summaries, and realtime.send() tells signed-in browsers on the private channel "omnispace:data" which store and
-- entities changed (no data in the message). Pages then read again through the api views as usual.
--
-- Safety
--   * Off for every store until a Super Admin adds a row to integration.store_push with enabled = true AND a Vault
--     secret named store_push_secret_<ORG> of at least 32 characters exists.
--   * The organization in the payload only chooses which secret to check; it must be a registered, active store.
--   * Pings older or newer than 5 minutes are refused; each signature is accepted once (replays refused).
--   * At most max_per_minute pushes per store per minute and max_records records per push.
--   * If the hourly bridge is loading the same entity at that moment (one running batch per store and entity), the
--     records wait in integration.store_push_inbox and load with the next push; the hourly chain also carries them.
--   * Only anon may call api.receive_store_push; nothing else changes for anon, and the store cannot read anything.
--
-- Rollback: supabase/rollback/rollback_m35_store_realtime_push.sql

-- ---------------------------------------------------------------- run type 'push'
alter table integration.sync_batch drop constraint sync_batch_run_type_check;
alter table integration.sync_batch add constraint sync_batch_run_type_check
  check (run_type in ('backfill','incremental','manual','retry','replay','push'));

-- ---------------------------------------------------------------- settings, replay guard, waiting records
create table integration.store_push (
  org_key        smallint primary key references org.organization (org_key),
  enabled        boolean not null default false,
  max_per_minute integer not null default 600 check (max_per_minute between 1 and 6000),
  max_records    integer not null default 1000 check (max_records between 1 and 5000),
  updated_at     timestamptz not null default now()
);
comment on table integration.store_push is
  'Stores allowed to push changed records (api.receive_store_push). The shared secret lives in Vault as store_push_secret_<ORG>.';

create table integration.store_push_seen (
  signature   text primary key,
  org_key     smallint not null references org.organization (org_key),
  received_at timestamptz not null default now()
);
create index store_push_seen_org_idx on integration.store_push_seen (org_key, received_at);

create table integration.store_push_inbox (
  inbox_id    bigint generated always as identity primary key,
  org_key     smallint not null references org.organization (org_key),
  entity      text not null check (entity in ('products','order_lines','returns','inventory_snapshots','expenses','control_totals')),
  records     jsonb not null check (jsonb_typeof(records) = 'array'),
  reason      text not null,
  received_at timestamptz not null default now()
);

alter table integration.store_push       enable row level security;
alter table integration.store_push_seen  enable row level security;
alter table integration.store_push_inbox enable row level security;
revoke all on integration.store_push, integration.store_push_seen, integration.store_push_inbox
  from public, anon, authenticated, omnispace_worker;
-- Super Admins may read them (no secrets are kept here); everyone else sees no rows.
grant select on integration.store_push, integration.store_push_seen, integration.store_push_inbox to authenticated;
create policy store_push_select on integration.store_push for select to authenticated using ((select app.has_role('super_admin')));
create policy store_push_seen_select on integration.store_push_seen for select to authenticated using ((select app.has_role('super_admin')));
create policy store_push_inbox_select on integration.store_push_inbox for select to authenticated using ((select app.has_role('super_admin')));

-- ---------------------------------------------------------------- HMAC (pgcrypto lives in schema extensions on Supabase)
create function integration._store_push_hmac(p_data text, p_key text) returns text
language plpgsql stable security definer set search_path = '' as $$
declare v_schema text; v_out text;
begin
  select n.nspname into v_schema from pg_extension e join pg_namespace n on n.oid = e.extnamespace where e.extname = 'pgcrypto';
  if v_schema is null then raise exception 'PGCRYPTO_MISSING' using errcode = 'PT500'; end if;
  execute format('select encode(%I.hmac(convert_to($1, ''UTF8''), convert_to($2, ''UTF8''), ''sha256''), ''hex'')', v_schema)
     into v_out using p_data, p_key;
  return v_out;
end $$;
revoke all on function integration._store_push_hmac(text, text) from public, anon, authenticated;

-- ---------------------------------------------------------------- loading one entity's records
-- Returns 'loaded', 'partial' (some records quarantined), 'deferred' (a load of this entity is running) or
-- 'deferred_error:<sqlstate>' (kept in the inbox; nothing half-applied).
create function integration._store_push_entity(p_org smallint, p_ssk smallint, p_entity text, p_records jsonb)
returns text
language plpgsql security definer set search_path = '' as $$
declare
  v_batch uuid; v_since timestamptz; v_until timestamptz; v_status text; v_n int; v_i int := 0; v_state text;
begin
  if jsonb_array_length(p_records) = 0 then return 'empty'; end if;
  if exists (select 1 from integration.sync_batch where source_system_key = p_ssk and entity = p_entity and status = 'running') then
    insert into integration.store_push_inbox (org_key, entity, records, reason) values (p_org, p_entity, p_records, 'load_running');
    return 'deferred';
  end if;
  select min((r ->> 'source_updated_at')::timestamptz), max((r ->> 'source_updated_at')::timestamptz)
    into v_since, v_until
    from jsonb_array_elements(p_records) r where integration._ts_ok(r -> 'source_updated_at');
  v_since := coalesce(v_since, now());
  v_until := coalesce(v_until, now()) + interval '1 millisecond';
  begin
    v_batch := integration.open_batch(p_org, p_ssk, p_entity, 'push', v_since, null, v_until);
    v_n := jsonb_array_length(p_records);
    while v_i < v_n loop
      perform integration.load_page(v_batch, jsonb_build_object(
        'entity', p_entity, 'contract_version', '1.3',
        'count', least(500, v_n - v_i),
        'data', (select jsonb_agg(e order by o) from jsonb_array_elements(p_records) with ordinality x(e, o)
                  where o > v_i and o <= v_i + 500)));
      v_i := v_i + 500;
    end loop;
    v_status := integration.finish_batch(v_batch, null, false) ->> 'status';
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate;
    insert into integration.store_push_inbox (org_key, entity, records, reason) values (p_org, p_entity, p_records, 'error_' || v_state);
    return 'deferred_error:' || v_state;
  end;
  return case v_status when 'succeeded' then 'loaded' else v_status end;
end $$;
revoke all on function integration._store_push_entity(smallint, smallint, text, jsonb) from public, anon, authenticated;

-- ---------------------------------------------------------------- the receiver
create function integration.receive_store_push(p_payload text, p_signature text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  c_entities constant text[] := array['products','order_lines','returns','inventory_snapshots','expenses','control_totals'];
  v_doc jsonb; v_code text; v_org smallint; v_ssk smallint; s integration.store_push; v_secret text;
  v_t bigint; v_v1 text; v_parts text[]; v_total int := 0; v_e text; v_res jsonb := '{}'; v_r text;
  v_changed text[] := '{}'; v_inbox record;
begin
  if p_payload is null or p_signature is null or length(p_payload) > 4000000 or length(p_signature) > 200 then
    raise exception 'TOO_LARGE_OR_EMPTY' using errcode = 'PT413';
  end if;
  begin
    v_doc := p_payload::jsonb;
  exception when others then
    raise exception 'UNAUTHORIZED' using errcode = 'PT401';
  end;
  v_code := v_doc ->> 'org';
  if jsonb_typeof(v_doc) <> 'object' or v_code is null or v_code !~ '^[A-Z][A-Z0-9]{1,9}$' then
    raise exception 'UNAUTHORIZED' using errcode = 'PT401';
  end if;
  select o.org_key into v_org from org.organization o
   where o.org_code = v_code and o.is_active and o.registry_status in ('approved', 'provisional');
  select * into s from integration.store_push where org_key = v_org and enabled;
  select ds.decrypted_secret into v_secret from vault.decrypted_secrets ds where ds.name = 'store_push_secret_' || v_code;
  if v_org is null or s.org_key is null or v_secret is null or length(v_secret) < 32
     or (select count(*) from org.source_system where org_key = v_org) <> 1 then
    raise exception 'UNAUTHORIZED' using errcode = 'PT401';
  end if;
  select source_system_key into v_ssk from org.source_system where org_key = v_org;

  -- signature "t=<unix seconds>,v1=<64 hex>"
  v_parts := regexp_match(p_signature, '^t=([0-9]{9,11}),v1=([0-9a-f]{64})$');
  if v_parts is null then raise exception 'UNAUTHORIZED' using errcode = 'PT401'; end if;
  v_t := v_parts[1]::bigint; v_v1 := v_parts[2];
  if abs(extract(epoch from now()) - v_t) > 300 then raise exception 'UNAUTHORIZED' using errcode = 'PT401'; end if;
  -- compare digests of both values, so the comparison time does not depend on how many characters match
  if md5(integration._store_push_hmac(v_t::text || '.' || p_payload, v_secret)) <> md5(v_v1) then
    raise exception 'UNAUTHORIZED' using errcode = 'PT401';
  end if;

  -- replay guard and rate limit
  delete from integration.store_push_seen where received_at < now() - interval '10 minutes';
  if (select count(*) from integration.store_push_seen where org_key = v_org and received_at > now() - interval '1 minute') >= s.max_per_minute then
    raise exception 'RATE_LIMITED' using errcode = 'PT429';
  end if;
  insert into integration.store_push_seen (signature, org_key) values (v_v1, v_org) on conflict do nothing;
  if not found then raise exception 'REPLAYED' using errcode = 'PT409'; end if;

  if v_doc ->> 'contract_version' is distinct from '1.3' or jsonb_typeof(v_doc -> 'entities') is distinct from 'object' then
    raise exception 'PAYLOAD_SHAPE' using errcode = 'PT400';
  end if;
  foreach v_e in array c_entities loop
    if v_doc -> 'entities' ? v_e then
      if jsonb_typeof(v_doc -> 'entities' -> v_e) <> 'array' then raise exception 'PAYLOAD_SHAPE' using errcode = 'PT400'; end if;
      v_total := v_total + jsonb_array_length(v_doc -> 'entities' -> v_e);
    end if;
  end loop;
  if exists (select 1 from jsonb_object_keys(v_doc -> 'entities') k where k <> all (c_entities)) then
    raise exception 'PAYLOAD_SHAPE' using errcode = 'PT400';
  end if;
  if v_total > s.max_records then raise exception 'TOO_MANY_RECORDS' using errcode = 'PT413'; end if;

  -- records that waited for a running load go first, then this push, in contract order (products before the lines
  -- that name them, lines before the returns that point at them)
  foreach v_e in array c_entities loop
    for v_inbox in select inbox_id, records from integration.store_push_inbox
                    where org_key = v_org and entity = v_e order by inbox_id loop
      if not exists (select 1 from integration.sync_batch where source_system_key = v_ssk and entity = v_e and status = 'running') then
        delete from integration.store_push_inbox where inbox_id = v_inbox.inbox_id;
        v_r := integration._store_push_entity(v_org, v_ssk, v_e, v_inbox.records);
        if v_r not like 'deferred%' then v_changed := v_changed || v_e; end if;
      end if;
    end loop;
    if v_doc -> 'entities' ? v_e then
      v_r := integration._store_push_entity(v_org, v_ssk, v_e, v_doc -> 'entities' -> v_e);
      v_res := v_res || jsonb_build_object(v_e, v_r);
      if v_r not like 'deferred%' and v_r <> 'empty' then v_changed := v_changed || v_e; end if;
    end if;
  end loop;

  if cardinality(v_changed) > 0 then
    perform reporting.refresh_changed();
    update integration.store_push set updated_at = now() where org_key = v_org;
    -- Tell open pages (signed-in users) what changed. Only names, no data. Skipped where Realtime is absent.
    if to_regprocedure('realtime.send(jsonb,text,text,boolean)') is not null then
      begin
        execute 'select realtime.send($1, $2, $3, $4)'
          using jsonb_build_object('org', v_code, 'entities', to_jsonb(array(select distinct x from unnest(v_changed) x order by 1)),
                                   'at', to_char(now() at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')),
                'data_changed', 'omnispace:data', true;
      exception when others then null;
      end;
    end if;
  end if;
  return jsonb_build_object('ok', true, 'org', v_code, 'results', v_res);
end $$;
revoke all on function integration.receive_store_push(text, text) from public, anon, authenticated;

-- PostgREST entry point. The store calls it with the central project's publishable key (role anon).
create function api.receive_store_push(payload text, signature text) returns jsonb
language sql security definer set search_path = '' as $$
  select integration.receive_store_push(payload, signature)
$$;
revoke all on function api.receive_store_push(text, text) from public, authenticated;
grant execute on function api.receive_store_push(text, text) to anon;
-- anon needs to reach the schema to call it. anon still holds no table, view or other function grant in api
-- (the M1/M2 tests check that), so this is the only thing anon can do there.
grant usage on schema api to anon;

-- ---------------------------------------------------------------- who may listen to the change channel
-- Supabase Realtime private channels check SELECT on realtime.messages. Only active signed-in users may join
-- "omnispace:data". Skipped where Realtime is absent (local test databases build a stand-in).
do $$
begin
  if to_regclass('realtime.messages') is not null and to_regprocedure('realtime.topic()') is not null then
    execute $p$create policy omnispace_data_listen on realtime.messages for select to authenticated
               using (realtime.topic() = 'omnispace:data' and app.is_active())$p$;
  end if;
end $$;

-- ---------------------------------------------------------------- record the change
select audit.write_event('migration.store_realtime_push', 'integration.store_push', null, null, 'success',
  '{"adds":"api.receive_store_push, integration.store_push, run type push, realtime channel omnispace:data","enabled_for":"no store"}'::jsonb,
  'system');
