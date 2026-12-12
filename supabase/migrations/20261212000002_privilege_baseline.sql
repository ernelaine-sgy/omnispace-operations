-- Milestone 1 / migration 2: default-deny privilege baseline.
revoke all on schema app, org, integration, core, reporting, audit from public, anon, authenticated;
revoke create on schema public from public;

-- Objects created by the migration role are born without access for public/anon/authenticated.
-- (Function EXECUTE is granted to PUBLIC by default in PostgreSQL; this removes that default.)
alter default privileges for role postgres revoke execute on functions from public;
alter default privileges for role postgres in schema public, app, org, integration, core, reporting, audit, api
  revoke all on tables    from anon, authenticated;
alter default privileges for role postgres in schema public, app, org, integration, core, reporting, audit, api
  revoke all on sequences from anon, authenticated;
alter default privileges for role postgres in schema public, app, org, integration, core, reporting, audit, api
  revoke all on functions from anon, authenticated;

-- The browser can reach the api schema only when signed in. anon gets nothing (M2 may revisit).
grant usage on schema api to authenticated;

-- Least-privilege worker role for the ETL (M3). NOLOGIN until the transport decision (D3);
-- never BYPASSRLS, never superuser. Table-level grants are added by the migrations that create the tables.
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'omnispace_worker') then
    create role omnispace_worker nologin noinherit nobypassrls nosuperuser;
  end if;
end $$;
grant usage on schema app, org, integration, audit to omnispace_worker;
