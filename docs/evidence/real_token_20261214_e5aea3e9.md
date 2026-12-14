# Real-token test, run e5aea3e9

- When (UTC): 2026-12-14T09:50:59+00:00
- Project: icoygxjegprsfnilrolq
- Method: real Supabase Auth sign-in, real TOTP, real Data API requests with the publishable key only
- Result: **58 passed, 0 failed**

| Result | Check | Detail on failure |
|---|---|---|
| PASS | Supabase project is reachable from this computer |  |
| PASS | api schema is exposed through the Data API (no PGRST106) |  |
| PASS | internal schema 'app' is NOT exposed |  |
| PASS | internal schema 'org' is NOT exposed |  |
| PASS | internal schema 'integration' is NOT exposed |  |
| PASS | internal schema 'audit' is NOT exposed |  |
| PASS | internal schema 'core' is NOT exposed |  |
| PASS | internal schema 'reporting' is NOT exposed |  |
| PASS | anonymous call to api.whoami is refused |  |
| PASS | anonymous read of api.v_organizations is refused |  |
| PASS | pending: real password sign-in returns a JWT |  |
| PASS | pending: JWT claims role=authenticated, aal=aal1 |  |
| PASS | exec: real password sign-in returns a JWT |  |
| PASS | exec: JWT claims role=authenticated, aal=aal1 |  |
| PASS | admin: real password sign-in returns a JWT |  |
| PASS | admin: JWT claims role=authenticated, aal=aal1 |  |
| PASS | wrong password is refused by Supabase Auth |  |
| PASS | pending: whoami says inactive |  |
| PASS | pending: sees no organizations |  |
| PASS | pending: sees no sync batches |  |
| PASS | pending: cannot list users |  |
| PASS | exec: whoami says active Executive |  |
| PASS | exec: sees 3 organizations incl. ZPU as pending |  |
| PASS | exec: sees 2 connections, none exposing endpoint or secret reference |  |
| PASS | exec: sees the 2 source systems |  |
| PASS | exec: sees no operational sync log |  |
| PASS | exec: sees no quarantined records |  |
| PASS | exec: sees no activity log (Super Admin only) |  |
| PASS | exec: can list users |  |
| PASS | exec: cannot activate a user |  |
| PASS | exec: cannot review quarantine |  |
| PASS | exec: can change own preferences |  |
| PASS | exec: cannot update organizations through the API |  |
| PASS | exec: cannot write to the audit log through the API |  |
| PASS | exec: may edit own user_metadata (Supabase allows it) ... |  |
| PASS | ... but is still an Executive: role comes from profiles, not metadata |  |
| PASS | a forged (edited) JWT is rejected by the Data API |  |
| PASS | admin: whoami says Super Admin at aal1 |  |
| PASS | admin aal1: admin action refused with MFA_REQUIRED |  |
| PASS | admin: a JWT edited to claim aal2 is rejected |  |
| PASS | admin aal1: can read the sync log (read access needs no MFA) |  |
| PASS | admin: TOTP factor enrolment |  |
| PASS | admin: TOTP challenge issued |  |
| PASS | admin: wrong TOTP code is refused |  |
| PASS | admin: correct TOTP code returns a new JWT |  |
| PASS | admin: new JWT is aal2 with totp in amr |  |
| PASS | admin aal2: activates the pending user |  |
| PASS | activation takes effect immediately, on the user's existing token |  |
| PASS | ... who can now see the organizations |  |
| PASS | admin aal2: cannot deactivate self |  |
| PASS | admin aal2: unknown role refused |  |
| PASS | admin aal2: invalid setting value refused (nothing changed) |  |
| PASS | admin aal2: unknown quarantine record -> 404 |  |
| PASS | admin aal2: deactivates the Executive |  |
| PASS | deactivation is immediate: the Executive's still-valid token now sees nothing |  |
| PASS | both changes are in the audit log, attributed to the admin |  |
| PASS | admin: sign-out accepted |  |
| PASS | after sign-out the refresh token no longer works |  |

No tokens, passwords or keys are recorded in this file.
