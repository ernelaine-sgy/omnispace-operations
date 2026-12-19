-- LOCAL TEST DATABASES ONLY. Mimics the parts of Supabase that the migrations rely on.
do $$ begin
  if not exists (select 1 from pg_roles where rolname='anon')          then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname='authenticated') then create role authenticated nologin; end if;
  if not exists (select 1 from pg_roles where rolname='service_role')  then create role service_role nologin bypassrls; end if;
end $$;
create schema if not exists auth;
create table if not exists auth.users (
  id uuid primary key default gen_random_uuid(), email text,
  raw_user_meta_data jsonb, last_sign_in_at timestamptz);
create or replace function auth.jwt() returns jsonb language sql stable as
  $f$ select coalesce(nullif(current_setting('request.jwt.claims', true), ''), '{}')::jsonb $f$;
create or replace function auth.uid() returns uuid language sql stable as
  $f$ select nullif(auth.jwt() ->> 'sub', '')::uuid $f$;
-- Real Supabase grants these so policies can call auth.uid() / auth.jwt().
grant usage on schema auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
-- Supabase Vault (LOCAL STUB ONLY: plain text, no encryption). Real projects have the supabase_vault extension with
-- the same function and view names, where secrets are encrypted at rest. Used by the sync runner tests (M6).
create schema if not exists vault;
create table if not exists vault.secrets (id uuid primary key default gen_random_uuid(), name text unique,
  description text not null default '', secret text not null, updated_at timestamptz not null default now());
create or replace view vault.decrypted_secrets as
  select id, name, description, secret, secret as decrypted_secret, updated_at from vault.secrets;
create or replace function vault.create_secret(new_secret text, new_name text default null, new_description text default '', new_key_id uuid default null)
returns uuid language sql as $f$ insert into vault.secrets (name, description, secret) values (new_name, new_description, new_secret) returning id $f$;
create or replace function vault.update_secret(secret_id uuid, new_secret text default null, new_name text default null,
  new_description text default null, new_key_id uuid default null) returns void language sql as $f$
  update vault.secrets set secret = coalesce(new_secret, secret), name = coalesce(new_name, name),
         description = coalesce(new_description, description), updated_at = now() where id = secret_id $f$;
revoke all on schema vault from public;
-- Supabase Realtime (LOCAL STUB ONLY): realtime.send() records the broadcast in realtime.messages, as the real one
-- does; realtime.topic() reads the topic a subscriber asks for. Used by the store push tests (M35).
create schema if not exists realtime;
create table if not exists realtime.messages (id bigserial primary key, topic text not null, extension text not null default 'broadcast',
  event text, payload jsonb, private boolean, inserted_at timestamptz not null default now());
alter table realtime.messages enable row level security;
create or replace function realtime.topic() returns text language sql stable as
  $f$ select nullif(current_setting('realtime.topic', true), '') $f$;
create or replace function realtime.send(payload jsonb, event text, topic text, private boolean default true) returns void
  language sql as $f$ insert into realtime.messages (topic, event, payload, private) values (topic, event, payload, private) $f$;
grant usage on schema realtime to authenticated;
grant select on realtime.messages to authenticated;
-- pgcrypto in schema extensions, where Supabase keeps it (used by the store push receiver, M35).
create schema if not exists extensions;
create extension if not exists pgcrypto schema extensions;
