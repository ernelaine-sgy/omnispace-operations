# Milestone 1 applied to Supabase project icoygxjegprsfnilrolq (2026-12-13)

Recorded from the tool outputs of that session (not re-runnable offline).

## Before: reset of the old prototype (authorized by the project owner)
Removed: schemas app, core, reporting, staging (CASCADE); 2 public views; 11 public functions; cron jobs
`omnispace-sync` (*/5 min) and `omnispace-purge-raw`; 13 legacy rows in supabase_migrations.schema_migrations.
Kept on purpose: public.rls_auto_enable, Supabase system schemas, extensions (http, pg_cron, pgcrypto,
pg_stat_statements, supabase_vault, uuid-ossp), and 3 Vault secrets (values never read; likely demo-org credentials).
After: no custom schemas, 0 cron jobs, nothing in public except rls_auto_enable, 0 legacy migration rows.

## Applied (in order) and recorded as versions 20261212000001..07
schemas, privilege_baseline, app_settings, audit_log, org_registry, seed_reference, rls_default_deny.

## Acceptance checks run against the live project
46 passed, 0 failed (same checks as supabase/tests/m1_foundation.sql (before the M2 access model); the 47th local check is scripts/audit-rls.sql,
equivalent to live check "every table in owned schemas has RLS enabled").

## Advisors
Security: 6 x INFO "RLS enabled, no policy" (app.system_settings, audit.audit_log, org.connection_check,
org.org_capability, org.org_connection, org.organization) — intended default-deny until Milestone 2.
Performance: 4 x INFO "unused index" on empty tables — no action.

## Not tested live
Real sign-in tokens and RLS policies (none exist yet), the Supabase CLI against this repo, MFA.
