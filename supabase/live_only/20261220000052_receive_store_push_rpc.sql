-- LIVE-ONLY RECORD, NOT A MIGRATION TO RUN (system review G-07).
-- This is the SQL the live central database recorded as migration 20261220000052_receive_store_push_rpc (applied
-- 20 Dec 2026, version 20261220020511). It was never added to supabase/migrations, so the repository could not
-- rebuild the live database. It is kept here, outside supabase/migrations, so the local tests and CI do not apply it
-- (it needs Supabase's extensions schema and puts a function in public), and so the next migration that decides its
-- future has the exact text. Copied from supabase_migrations.schema_migrations on 22 Dec 2026, unchanged below.
--
-- Review notes for that decision (not changes):
-- * api.rotate_store_push_secret checks app.has_role('super_admin') but not app.admin_gate(), so it skips the
--   two-step verification requirement that migration 58 can switch on, and it writes no audit event.
-- * public.receive_store_push and api.receive_store_push are executable by anon (by design: the store signs each
--   call with an HMAC secret; the timestamp window is 300 seconds).
-- * The system review recommends parking store push (one ingestion path: loader + bridge).

-- Signed RPC receiver (/rest/v1/rpc/receive_store_push) for store real-time push triggers (omnispace_rt_*).

create table if not exists integration.push_signing_secret (
  org_key    smallint primary key references org.organization (org_key) on delete cascade,
  secret     text not null check (length(secret) >= 32),
  rotated_at timestamptz not null default now()
);

alter table integration.push_signing_secret enable row level security;
revoke all on table integration.push_signing_secret from public, anon, authenticated;
grant select, insert, update on table integration.push_signing_secret to omnispace_worker;

create or replace function api.rotate_store_push_secret(p_org_code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_org_key smallint;
  v_org_code text;
  v_secret text;
  v_rotated timestamptz := now();
begin
  if not app.has_role('super_admin') then
    raise exception 'FORBIDDEN' using errcode = 'PT403';
  end if;

  select org_key, org_code into v_org_key, v_org_code
  from org.organization
  where org_code = upper(btrim(p_org_code));

  if v_org_key is null then
    raise exception 'ORG_NOT_FOUND' using errcode = 'PT404';
  end if;

  v_secret := encode(extensions.gen_random_bytes(24), 'hex');

  insert into integration.push_signing_secret (org_key, secret, rotated_at)
  values (v_org_key, v_secret, v_rotated)
  on conflict (org_key) do update
    set secret = excluded.secret,
        rotated_at = excluded.rotated_at;

  return jsonb_build_object(
    'org_code', v_org_code,
    'secret', v_secret,
    'rotated_at', v_rotated
  );
end $$;

grant execute on function api.rotate_store_push_secret(text) to authenticated;

create or replace function integration.verify_and_receive_store_push(
  p_payload text,
  p_signature text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ts_str text;
  v_sig_hex text;
  v_ts bigint;
  v_json jsonb;
  v_org_code text;
  v_org_key smallint;
  v_secret text;
  v_expected_ts text;
  v_expected_raw text;
  v_base_event_id text;
  v_entity text;
  v_entities text[];
  v_results jsonb := '[]'::jsonb;
  v_res jsonb;
begin
  if p_payload is null or p_signature is null then
    raise exception 'MISSING_PAYLOAD_OR_SIGNATURE' using errcode = 'PT400';
  end if;

  v_ts_str := substring(p_signature from 't=([0-9]+)');
  v_sig_hex := lower(substring(p_signature from 'v1=([0-9a-fA-F]+)'));

  if v_ts_str is null or v_sig_hex is null then
    raise exception 'INVALID_SIGNATURE_FORMAT' using errcode = 'PT401';
  end if;

  v_ts := v_ts_str::bigint;
  if abs(extract(epoch from now())::bigint - v_ts) > 300 then
    raise exception 'SIGNATURE_EXPIRED' using errcode = 'PT401';
  end if;

  begin
    v_json := p_payload::jsonb;
  exception when others then
    raise exception 'INVALID_JSON_PAYLOAD' using errcode = 'PT400';
  end;

  v_org_code := upper(btrim(coalesce(v_json->>'org_code', v_json->>'org', '')));
  if v_org_code = '' then
    raise exception 'MISSING_ORG_CODE' using errcode = 'PT400';
  end if;

  select o.org_key, s.secret
  into v_org_key, v_secret
  from org.organization o
  join integration.push_signing_secret s on s.org_key = o.org_key
  where o.org_code = v_org_code;

  if v_org_key is null or v_secret is null then
    raise exception 'PUSH_SECRET_NOT_CONFIGURED' using errcode = 'PT401';
  end if;

  v_expected_ts := encode(extensions.hmac(convert_to(v_ts_str || '.' || p_payload, 'UTF8'), convert_to(v_secret, 'UTF8'), 'sha256'), 'hex');
  v_expected_raw := encode(extensions.hmac(convert_to(p_payload, 'UTF8'), convert_to(v_secret, 'UTF8'), 'sha256'), 'hex');

  if v_sig_hex <> v_expected_ts and v_sig_hex <> v_expected_raw then
    raise exception 'INVALID_SIGNATURE' using errcode = 'PT401';
  end if;

  v_base_event_id := coalesce(
    nullif(btrim(v_json->>'event_id'), ''),
    encode(extensions.digest(convert_to(p_payload, 'UTF8'), 'sha256'), 'hex')
  );

  if jsonb_typeof(v_json->'entities') = 'array' then
    select array_agg(elem) into v_entities
    from jsonb_array_elements_text(v_json->'entities') as elem;
  elsif nullif(btrim(v_json->>'entity'), '') is not null then
    v_entities := array[btrim(v_json->>'entity')];
  else
    v_entities := array['order_lines'];
  end if;

  foreach v_entity in array v_entities loop
    v_res := integration.ingest_webhook_event(
      v_org_code,
      v_entity,
      v_base_event_id || ':' || v_entity,
      v_json
    );
    v_results := v_results || jsonb_build_array(v_res || jsonb_build_object('entity', v_entity));
  end loop;

  return jsonb_build_object('ok', true, 'org_code', v_org_code, 'results', v_results);
end $$;

revoke all on function integration.verify_and_receive_store_push(text, text) from public, anon, authenticated;

create or replace function public.receive_store_push(payload text, signature text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  return integration.verify_and_receive_store_push(payload, signature);
end $$;

grant execute on function public.receive_store_push(text, text) to anon, authenticated;

create or replace function api.receive_store_push(payload text, signature text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  return integration.verify_and_receive_store_push(payload, signature);
end $$;

grant execute on function api.receive_store_push(text, text) to anon, authenticated;
