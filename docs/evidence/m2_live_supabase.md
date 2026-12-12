# Milestone 2 applied to Supabase project icoygxjegprsfnilrolq (2026-12-13)

Recorded from the tool outputs of that session (not re-runnable offline).

## Applied (in order), recorded as versions 20261212000008..13
settings_mfa_flag, profiles, authz_helpers, rls_policies, api_surface, bootstrap_super_admin.
Before applying: 0 rows in auth.users, 0 triggers on auth.users, 7 migrations applied.

## Acceptance run
`supabase/tests/live/m2_live.sql` (the same checks as `supabase/tests/m2_auth.sql`, minus the transaction wrapper) was executed
through the SQL tool. It always ends with a deliberate exception so that everything rolls back. Result returned in the error text:

    LIVE_M2_RESULT passed=71 failed=0 failures=none

Afterwards: auth.users 0, app.profiles 0, audit_log 1 (the original seed event), 13 migrations. Nothing leaked.
These checks impersonate users with `set local role` plus `request.jwt.claims`; they do NOT use real Supabase sign-in tokens.

## Live structural checks
- app.system_settings: 5 rows
- functions executable by `authenticated` in api/app/org/audit: exactly the 8 documented (api.admin_set_user_active, admin_set_user_role,
  admin_update_setting, list_users, update_my_preferences, whoami, app.has_role, app.is_active)
- functions executable by `anon`: none
- SECURITY DEFINER functions without a pinned search_path: none

## Advisors
Security: no findings (the six M1 "RLS enabled, no policy" notices are gone because the policies now exist).
Performance: 4 x INFO "unused index" on empty tables, no action.

## Not tested live
- Real sign-up, e-mail confirmation, TOTP enrolment and real aal2 tokens from Supabase Auth
- PostgREST calls through the Data API with a real JWT (only the `api` schema is configured to be exposed, via config.toml; the project setting itself was not changed or inspected)
- The Supabase CLI against this repo
