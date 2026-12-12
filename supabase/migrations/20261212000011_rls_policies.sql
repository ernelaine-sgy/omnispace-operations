-- Milestone 2 / migration 11: read-only table access for signed-in users, filtered by RLS. No write grants exist
-- for authenticated or anon anywhere: every write goes through an audited SECURITY DEFINER RPC (migration 12).
grant select on app.profiles, app.system_settings, org.organization, org.org_capability,
                org.connection_check, audit.audit_log to authenticated;
-- Executives may view integration status but never the endpoint, secret reference or overlap setting.
grant select (org_key, transport, schedule_minutes, is_enabled, status, last_success_at, last_check_at, last_check_result)
  on org.org_connection to authenticated;

create policy profiles_select on app.profiles for select to authenticated
  using (id = (select auth.uid()) or (select app.is_active()));
create policy settings_select on app.system_settings for select to authenticated
  using ((select app.has_role('super_admin')));
create policy organization_select on org.organization for select to authenticated
  using ((select app.is_active()));
create policy org_connection_select on org.org_connection for select to authenticated
  using ((select app.is_active()));
create policy org_capability_select on org.org_capability for select to authenticated
  using ((select app.is_active()));
create policy connection_check_select on org.connection_check for select to authenticated
  using ((select app.is_active()));
create policy audit_log_select on audit.audit_log for select to authenticated
  using ((select app.is_active()));
