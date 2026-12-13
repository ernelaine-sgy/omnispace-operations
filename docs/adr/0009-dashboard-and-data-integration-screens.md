# ADR 0009: Dashboard and Data Integration screens (Milestone 7)

Date: 2026-12-13. Status: accepted (built and tested locally; deployment is D26).

## Context
The owner asked for the first two operational screens on top of the existing M5 reporting views and the M6 sync
runner, without any competing ETL or sync design.

## Decisions
1. **No new data path.** The Dashboard reads only the M5 `api` views (`v_daily_kpis`, the `v_channel_share_monthly*`
   views, `v_target_vs_actual`, `v_org_connections`, `v_organizations`). Data Integration reads the M3 views and one
   new read-only RPC, and writes only through the three M6 admin RPCs. The only sync mechanism remains pg_cron →
   `sync-runner`. "Sync Now" just sets `sync_requested_at`, and the next 5-minute tick picks it up.
2. **One new database function, `api.admin_connection_overview()`** (migration 30). Executives can read
   `v_org_connections`, but it carries no endpoint or error detail, and the connection table itself is not readable
   from the browser. Super Admins need one consolidated, secret-free view per organization: masked key,
   password-stored flag, last error, next sync (computed the same way the runner decides "due"), quarantine and
   reconciliation counts. A SECURITY DEFINER function with an explicit role check returns exactly that and nothing
   more, and includes ZPU (no connection row) as "not configured".
3. **A1 in the UI.**
   - Gross profit and margin use costed lines only.
   - Margin = gross profit ÷ costed net sales.
   - Coverage is always shown.
   - "Not tracked" replaces any value when nothing is costed.
   - A notice names the organizations without cost.
   - The UI never turns a NULL cost into ₱0.
4. **A3 in the UI.** Walk-in, Online and Unmapped are three separate cards, always shown, even at 0%. Unmapped is
   explained as "the store does not record it", and is never split by guesswork.
5. **MFA is enforced by the database; the UI only helps reach it.** The app tries the action first. When the database
   answers `MFA_REQUIRED`, the app runs Supabase Auth TOTP (enrol with a QR code if needed, otherwise challenge and
   verify) and retries once. The app holds no privileged key and makes no permission decision of its own.
6. **Fail closed.**
   - If the `api` schema is not exposed (D18) or the profile cannot be read, nothing is shown.
   - If the reporting layer is missing (D23/D24), the screen says so; it does not show zeros.
7. **Batches list.** Backfills create many empty 45-day windows. The screen lists the batches that carried rows or
   did not succeed, and states how many empty windows it hides. Nothing is deleted.

## Testing approach
Supabase Auth and PostgREST cannot run in this environment, so `tests/ui/stand_in.mjs` imitates their HTTP behaviour
over the **real** local central database:
- every request runs as `authenticated`/`anon` with `request.jwt.claims`, exactly like PostgREST;
- TOTP codes are real RFC 6238 codes.

Real Chromium drives a production build through Playwright. The expected numbers are computed independently in SQL.
What the stand-in cannot prove (real GoTrue, real PostgREST, Vault encryption, Deno, pg_cron) is listed in
`docs/production/live_verification_plan.md`.
