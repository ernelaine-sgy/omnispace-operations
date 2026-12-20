#!/usr/bin/env bash
# Each deliberate security break must make supabase/tests/m2_auth.sql FAIL. Uses the disposable test database only.
cd "$(dirname "$0")/.."
D="psql -d omnispace_central_test -v ON_ERROR_STOP=1 -qAt"
caught=0; total=0
check(){ out=$($D -f supabase/tests/m2_auth.sql 2>&1); total=$((total+1))
  if echo "$out" | grep -q "M2 TESTS FAILED"; then caught=$((caught+1)); echo "CAUGHT: $1  ->  $(echo "$out" | grep -o 'failed: .*' | cut -c1-140)"; else echo "MISSED: $1"; fi; }
mut(){ $D -c "$2" >/dev/null 2>&1 || echo "  (mutation SQL failed for: $1)"; check "$1"; $D -c "$3" >/dev/null 2>&1; }
# function mutation: replace a substring inside a function definition, then restore the original text
fmut(){ fn="$2"; orig=$($D -c "select pg_get_functiondef('$fn'::regprocedure)"); mod="${orig//"$3"/"$4"}"
  [ "$orig" = "$mod" ] && { echo "  (substring not found for: $1)"; }
  echo "$mod" | $D -f - >/dev/null 2>&1; check "$1"; echo "$orig" | $D -f - >/dev/null 2>&1; }

mut "authenticated may UPDATE profiles directly" "grant update on app.profiles to authenticated; create policy evil_upd on app.profiles for update to authenticated using (id = (select auth.uid()))" "drop policy evil_upd on app.profiles; revoke update on app.profiles from authenticated"
mut "audit log readable by every active user again" "drop policy audit_log_select on audit.audit_log; create policy audit_log_select on audit.audit_log for select to authenticated using ((select app.is_active()))" "drop policy audit_log_select on audit.audit_log; create policy audit_log_select on audit.audit_log for select to authenticated using ((select app.has_role('super_admin')))"
mut "audit policy becomes USING (true)" "drop policy audit_log_select on audit.audit_log; create policy audit_log_select on audit.audit_log for select to authenticated using (true)" "drop policy audit_log_select on audit.audit_log; create policy audit_log_select on audit.audit_log for select to authenticated using ((select app.has_role('super_admin')))"
mut "settings readable by any active user" "drop policy settings_select on app.system_settings; create policy settings_select on app.system_settings for select to authenticated using ((select app.is_active()))" "drop policy settings_select on app.system_settings; create policy settings_select on app.system_settings for select to authenticated using ((select app.has_role('super_admin')))"
mut "new accounts start ACTIVE" "alter table app.profiles alter column is_active set default true; create or replace function app.handle_new_user() returns trigger language plpgsql security definer set search_path = '' as \$f\$ begin insert into app.profiles (id, is_active) values (new.id, true) on conflict (id) do nothing; return new; end \$f\$" "alter table app.profiles alter column is_active set default false; create or replace function app.handle_new_user() returns trigger language plpgsql security definer set search_path = '' as \$f\$ begin insert into app.profiles (id) values (new.id) on conflict (id) do nothing; return new; end \$f\$"
mut "bootstrap callable by authenticated" "grant execute on function app.bootstrap_super_admin(text) to authenticated" "revoke execute on function app.bootstrap_super_admin(text) from authenticated"
mut "anon can read the audit view" "grant usage on schema api to anon; grant select on api.v_audit_log to anon" "revoke select on api.v_audit_log from anon; revoke usage on schema api from anon"
mut "connection endpoint column exposed" "grant select (endpoint) on org.org_connection to authenticated" "revoke select (endpoint) on org.org_connection from authenticated"
# Migration 47 removed the MFA check from admin_gate, so the gate's role check is the break tested here instead.
fmut "Super Admin role check removed from admin_gate" "app.admin_gate()" "if not app.has_role('super_admin')" "if false and not app.has_role('super_admin')"
fmut "self-modification guard removed"      "api.admin_set_user_active(uuid,boolean)" "if p_user = (select auth.uid())" "if false and p_user = (select auth.uid())"
fmut "is_active check dropped from has_role" "app.has_role(text)" "p.is_active and p.archived_at is null and" ""
echo; echo "mutations caught: $caught / $total"; [ "$caught" = "$total" ]
