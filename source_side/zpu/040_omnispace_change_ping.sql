-- 040_omnispace_change_ping.sql: tell OmniSpace right away when ZPU's data changes.
--
-- For ZPU Computers PH's Supabase project. Install after 010, 020 and 030 (it uses their schema omnispace_api).
--
-- WHAT IT DOES
--   After any insert, update or delete on the tables OmniSpace reads (products, product_costs, orders, order_items,
--   order_returns, expenses), one small HTTPS request goes to OmniSpace saying "ZPU changed". OmniSpace then starts
--   its normal load early, about two minutes later, instead of waiting for the next hourly run. The request carries
--   no business data: only {"org":"ZPU","sent_at":"..."}, signed with a shared secret so OmniSpace knows it is real.
--   OmniSpace still reads the actual changes through the existing gateway (020/030) with its sync user.
--
--   * One trigger per statement, not per row: a statement that changes 500 rows sends at most one request.
--   * At most one request every 30 seconds (throttle_seconds). Changes inside that gap are still picked up, because
--     the load that the earlier request started waits 90 seconds before it reads.
--   * The request is sent by Supabase's pg_net extension after the transaction commits. A rolled-back change sends
--     nothing. pg_net never makes ZPU's own statement wait for OmniSpace.
--   * If anything in here fails (pg_net missing, OmniSpace down, bad settings), ZPU's own insert, update or delete
--     still succeeds; only a warning is logged. OmniSpace's hourly run remains the safety net.
--
-- WHAT IT CREATES (schema omnispace_api only; no existing table, column, policy, grant or trigger changes)
--   table omnispace_api.change_ping_config  (endpoint_url, secret, enabled, throttle_seconds), one row, RLS on,
--                                            no policies, no grants to anon or authenticated
--   table omnispace_api.change_ping_state   (last_ping_at, pings_sent), one row, same protection
--   function omnispace_api.change_ping()     statement trigger function, SECURITY DEFINER, empty search_path
--   triggers omnispace_change_ping on each table listed above that exists
--
-- AFTER INSTALLING (it starts switched off)
--   OmniSpace gives ZPU the endpoint address and a secret (at least 32 characters) through a private channel. Then:
--     update omnispace_api.change_ping_config
--        set endpoint_url = '<address from OmniSpace>', secret = '<secret from OmniSpace>', enabled = true;
--   To pause: update omnispace_api.change_ping_config set enabled = false;
--   To remove: 040_omnispace_change_ping_rollback.sql
--
-- NEEDS: the pg_net extension (Database > Extensions > pg_net) and pgcrypto (on by default in Supabase).

do $$
begin
  if to_regnamespace('omnispace_api') is null then
    raise exception 'Schema omnispace_api is missing. Install 010, 020 and 030 first.';
  end if;
  if to_regprocedure('net.http_post(text, jsonb, jsonb, jsonb, integer)') is null then
    raise exception 'The pg_net extension is not enabled. Enable it under Database > Extensions, then run this again.';
  end if;
  if not exists (select 1 from pg_extension where extname = 'pgcrypto') then
    raise exception 'The pgcrypto extension is not enabled. Enable it under Database > Extensions, then run this again.';
  end if;
end $$;

create table if not exists omnispace_api.change_ping_config (
  id               boolean primary key default true check (id),
  endpoint_url     text check (endpoint_url is null or endpoint_url ~ '^https://[A-Za-z0-9.-]+(:[0-9]+)?/[A-Za-z0-9/_.-]*$'),
  secret           text check (secret is null or length(secret) >= 32),
  enabled          boolean not null default false,
  throttle_seconds integer not null default 30 check (throttle_seconds between 5 and 3600),
  org_code         text not null default 'ZPU' check (org_code ~ '^[A-Z][A-Z0-9]{1,9}$')
);
insert into omnispace_api.change_ping_config (id) values (true) on conflict (id) do nothing;

create table if not exists omnispace_api.change_ping_state (
  id           boolean primary key default true check (id),
  last_ping_at timestamptz,
  pings_sent   bigint not null default 0
);
insert into omnispace_api.change_ping_state (id) values (true) on conflict (id) do nothing;

alter table omnispace_api.change_ping_config enable row level security;
alter table omnispace_api.change_ping_state  enable row level security;
revoke all on omnispace_api.change_ping_config, omnispace_api.change_ping_state from public;
do $$
declare r text;
begin
  foreach r in array array['anon', 'authenticated', 'service_role'] loop
    if exists (select 1 from pg_roles where rolname = r) then
      execute format('revoke all on omnispace_api.change_ping_config, omnispace_api.change_ping_state from %I', r);
    end if;
  end loop;
end $$;

-- pgcrypto's hmac(): Supabase keeps it in schema extensions, a plain PostgreSQL often in public. Dynamic SQL finds it.
create or replace function omnispace_api.change_ping_hmac(p_data text, p_key text) returns text
language plpgsql stable security definer set search_path = '' as $$
declare v_schema text; v_out text;
begin
  select n.nspname into v_schema from pg_extension e join pg_namespace n on n.oid = e.extnamespace
   where e.extname = 'pgcrypto';
  execute format('select encode(%I.hmac(convert_to($1, ''UTF8''), convert_to($2, ''UTF8''), ''sha256''), ''hex'')', v_schema)
     into v_out using p_data, p_key;
  return v_out;
end $$;

create or replace function omnispace_api.change_ping() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  c        omnispace_api.change_ping_config%rowtype;
  v_now    timestamptz := clock_timestamp();
  v_sent   boolean := false;
  v_t      text;
  v_body   jsonb;
  v_sig    text;
begin
  begin
    select * into c from omnispace_api.change_ping_config where id;
    if not found or not c.enabled or c.endpoint_url is null or c.secret is null then
      return null;
    end if;
    -- Throttle. SKIP LOCKED: if another transaction is sending a ping right now, this one does not wait for it.
    update omnispace_api.change_ping_state s
       set last_ping_at = v_now, pings_sent = s.pings_sent + 1
     where s.id = (select id from omnispace_api.change_ping_state
                    where id and (last_ping_at is null or last_ping_at <= v_now - make_interval(secs => c.throttle_seconds))
                    for update skip locked)
    returning true into v_sent;
    if not coalesce(v_sent, false) then
      return null;
    end if;
    v_t    := floor(extract(epoch from v_now))::bigint::text;
    v_body := jsonb_build_object('org', c.org_code, 'sent_at', to_char(v_now at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'));
    -- pg_net sends the body as jsonb's text form; the signature is computed over exactly that text.
    v_sig  := omnispace_api.change_ping_hmac(v_t || '.' || v_body::text, c.secret);
    perform net.http_post(
      url     := c.endpoint_url,
      body    := v_body,
      headers := jsonb_build_object('Content-Type', 'application/json',
                                    'x-omnispace-signature', 't=' || v_t || ',v1=' || v_sig),
      timeout_milliseconds := 5000);
  exception when others then
    raise warning 'OmniSpace change ping skipped: %', sqlerrm;
  end;
  return null;
end $$;

revoke all on function omnispace_api.change_ping(), omnispace_api.change_ping_hmac(text, text) from public;

do $$
declare t text;
begin
  foreach t in array array['products', 'product_costs', 'orders', 'order_items', 'order_returns', 'expenses'] loop
    if to_regclass('public.' || t) is not null then
      execute format('drop trigger if exists omnispace_change_ping on public.%I', t);
      execute format('create trigger omnispace_change_ping after insert or update or delete on public.%I
                      for each statement execute function omnispace_api.change_ping()', t);
    end if;
  end loop;
end $$;
