-- =====================================================================
-- OmniSpace sync access (runs in an ORGANIZATION's Supabase project)
--
-- Purpose: let exactly one kind of caller, the OmniSpace sync user, run the
-- read-only adapter (omnispace_api.meta / omnispace_api.get_page) over the
-- Supabase Data API (HTTPS), using the organization's publishable key plus the
-- sync user's own sign-in. Nothing else is opened.
--
-- Prerequisites, in this order:
--   1. The organization's change-tracking script (010_*_change_tracking.sql).
--   2. The organization's adapter (020_omnispace_api_adapter.sql).
--   3. This script, run once in the SQL editor as the project owner (postgres).
--
-- What it creates (all in the new schema omnispace_sync; nothing else changes):
--   omnispace_sync.allowed_user  the sync users allowed to call the adapter
--   omnispace_sync.meta()        wrapper around omnispace_api.meta()
--   omnispace_sync.get_page(...) wrapper around omnispace_api.get_page(...)
--
-- What it does NOT do:
--   * It does not expose omnispace_api. Only omnispace_sync is added to the
--     Data API's exposed schemas (Project Settings > Data API).
--   * It does not grant anything to anon. Calls without a signed-in user fail.
--   * It does not change any of the organization's own tables, policies or roles.
--   * The organization's secret / service_role key is never needed.
--   * It does not make the sync user see LESS than other signed-in users. The sync user is an
--     ordinary authenticated user, so it can still read, through the organization's own public
--     API, whatever the organization's existing policies already give to every signed-in user
--     (or to anon). Example: ProSportsGear's policies let anon and authenticated read nine
--     catalog tables (products, product_variants, brands, departments, activities,
--     activity_classifications, activity_classification_map, product_activities,
--     product_audiences). That is pre-existing public data, not opened by this script.
--     The gateway controls access to the ADAPTER only.
--
-- After running it:
--   a. Create the sync user in Authentication > Users (email + strong password,
--      "Auto Confirm User" on). Give it NO staff, admin or customer record.
--   b. Allow it (replace the email):
--        insert into omnispace_sync.allowed_user (user_id, note)
--        select id, 'OmniSpace sync user' from auth.users
--        where email = 'omnispace-sync@example.com';
--   c. Add omnispace_sync to Exposed schemas in Project Settings > Data API.
--   d. Hand the password to OmniSpace through the agreed secure channel.
--
-- To revoke access: delete from omnispace_sync.allowed_user where ...;
-- (or delete the sync user; its allow-list row is removed with it).
-- To undo everything: drop schema omnispace_sync cascade;
--   and remove omnispace_sync from Exposed schemas.
--
-- Safe to run more than once.
-- =====================================================================
begin;

do $$ begin
  if to_regprocedure('omnispace_api.get_page(text,text,text,text,integer)') is null
     or to_regprocedure('omnispace_api.meta()') is null then
    raise exception 'Run the OmniSpace adapter (020_omnispace_api_adapter.sql) before this script.';
  end if;
end $$;

create schema if not exists omnispace_sync;
revoke all on schema omnispace_sync from public, anon, authenticated;
grant usage on schema omnispace_sync to authenticated;

-- ---------- who may call the adapter ----------
create table if not exists omnispace_sync.allowed_user (
  user_id  uuid primary key references auth.users (id) on delete cascade,
  note     text not null default 'OmniSpace sync user',
  added_at timestamptz not null default now()
);
alter table omnispace_sync.allowed_user enable row level security;
-- no policies: nobody reaches this table through the Data API
revoke all on table omnispace_sync.allowed_user from public, anon, authenticated;

-- ---------- the gate ----------
create or replace function omnispace_sync.assert_sync_user() returns void
language plpgsql stable security definer set search_path = '' as $$
declare
  v_uid uuid := (select auth.uid());
begin
  if v_uid is null
     or not exists (select 1 from omnispace_sync.allowed_user a where a.user_id = v_uid) then
    raise exception 'OmniSpace sync access denied'
      using errcode = '42501', hint = 'Sign in as the OmniSpace sync user.';
  end if;
end $$;

-- ---------- the two calls OmniSpace makes ----------
-- Parameter names match the contract v1.3 request fields, so the Data API body is
--   POST /rest/v1/rpc/get_page   (header Content-Profile: omnispace_sync)
--   {"entity":"order_lines","updated_since":"...","after_key":null,
--    "updated_until":"...","limit":500}
create or replace function omnispace_sync.meta() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform omnispace_sync.assert_sync_user();
  return omnispace_api.meta();
end $$;

create or replace function omnispace_sync.get_page(
  entity        text,
  updated_since text,
  after_key     text    default null,
  updated_until text    default null,
  "limit"       integer default 500
) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform omnispace_sync.assert_sync_user();
  return omnispace_api.get_page(entity, updated_since, after_key, updated_until, "limit");
end $$;

revoke all on function omnispace_sync.assert_sync_user() from public, anon, authenticated;
revoke all on function omnispace_sync.meta() from public, anon, authenticated;
revoke all on function omnispace_sync.get_page(text, text, text, text, integer) from public, anon, authenticated;
grant execute on function omnispace_sync.meta() to authenticated;
grant execute on function omnispace_sync.get_page(text, text, text, text, integer) to authenticated;

comment on schema omnispace_sync is
  'OmniSpace read-only sync gateway. Only users listed in omnispace_sync.allowed_user can call meta() and get_page().';

commit;
