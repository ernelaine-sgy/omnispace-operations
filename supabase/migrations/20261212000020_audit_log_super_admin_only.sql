-- Milestone 3 / migration 20: only Super Admins may read the audit log (approved by the project owner 2026-12-13).
-- Master prompt section 4: viewing system logs is a Super Admin permission; Executives view dashboards and reports.
-- Migration 11 let every ACTIVE user read audit.audit_log; this narrows it. Nothing else changes: the log stays
-- append-only, the worker and SECURITY DEFINER RPCs still write through audit.write_event(), and api.v_audit_log
-- (security_invoker) follows the policy automatically.
drop policy audit_log_select on audit.audit_log;
create policy audit_log_select on audit.audit_log for select to authenticated
  using ((select app.has_role('super_admin')));

select audit.write_event('migration.audit_log_super_admin_only', 'audit.audit_log', null, null, 'success',
  '{"read_access":"super_admin only (was: any active user)","approved_by":"project owner, 2026-12-13"}'::jsonb, 'system');
