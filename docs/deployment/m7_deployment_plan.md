# Deployment plan: Milestone 7 (Dashboard and Data Integration screens)

Target: central project `icoygxjegprsfnilrolq`, plus the Vercel project that hosts the app.

**Status: waiting for the owner's explicit approval (D26). Nothing here has been run against the live project or
deployed to Vercel production.**

**Depends on:**
- **D18** (`api` exposed). Without it the app fails closed: "Access level unavailable … decision D18".
- **D23 and D24.** Without them the Dashboard says the reporting layer is not installed.
- **D25.** Without it Data Integration has no runner, so the cards stay "Not configured".

Order: D18 → D19 → D23 → D24 → D25 → D26.

## 1. What changes
| Part | Creates | Touches existing objects |
|---|---|---|
| Migration 30 `20261212000030_data_integration_overview` | One function, `api.admin_connection_overview()`: SECURITY DEFINER, `search_path=''`, stable, Super Admin only (`PT403` otherwise), read-only (no MFA needed to read). Execute is granted to `authenticated` and revoked from `public` and `anon`. One audit event | none (no table, column, policy or data change) |
| App (Vercel) | Dashboard and Data Integration screens; `lib/reporting.js`, `lib/integration.js`, `lib/mfa.js` | Removes the legacy demo components that read the old `api_<org>` views. Other pages stay placeholders |
| Environment | none new. The app uses only `NEXT_PUBLIC_SUPABASE_URL` and `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` | — |

## 2. Expected impact
**Security:**
- The overview never returns the password, the Vault secret id or the full publishable key. It returns only the masked
  key (first 18 and last 4 characters) and "password stored: yes/no". Tested: M7 SQL checks and the UI tests.
- Every write (configure, enable/disable, Sync Now) still goes through the M6 RPCs, which need MFA (`aal2`).
- The screen gets the user to `aal2` with Supabase Auth TOTP: it enrols if the user has no factor, otherwise it
  challenges. The **database** is what refuses `aal1`.
- **Executives:** the sidebar hides Data Integration, the app refuses the page, and the database refuses the RPC.

**Load:**
- The Dashboard makes one paged read per view, in pages of 1,000 rows.
- Data Integration makes four reads: the overview, up to 300 latest batches, 50 run-log rows and 200 open quarantine
  rows.

**Expected advisor results:** none new. The function follows the existing admin-RPC pattern.

## 3. Before applying
1. D18, D19, D23, D24 and D25 are done, and their live checks passed.
2. Fingerprint the live database. It must equal the "migrations 1-29" reference in
   `docs/evidence/reference_fingerprints.txt`.

## 4. Applying
1. Apply migration 30.
2. Run `supabase/tests/live/m7_live.sql`. It must report `LIVE_M7_RESULT passed=18 failed=0`. It runs in a
   rolled-back transaction, so no data changes.
3. Fingerprint again. It must equal the "migrations 1-30" reference.
4. **App:**
   - Merge `feature/dashboard-data-integration` (after PR #1) to `main`. Vercel then builds production.
   - **Do not merge before D18.** Until then production would show "Access level unavailable" to every user.
     Vercel *preview* builds of the branch are harmless: they show the same fail-closed message.

## 5. Live verification (record in `docs/evidence/m7_live_supabase.md`)
1. Run `scripts/real_token_test.py run` again. Its 3 M7 checks now run instead of being skipped.
2. **As the Super Admin, on the deployed app:**
   - Data Integration shows PSG, KPOP and ZPU.
   - Sync Now asks for MFA, then the card shows "Sync now requested".
   - Within 5 minutes the request is cleared and "Last successful sync" moves.
3. **As an Executive:** Data Integration is not in the sidebar, and opening `/data-integration` is refused.
4. **On the Dashboard** (organization filter, three days): the numbers equal
   `select … from api.v_daily_kpis` for the same days. This is the procedure's spot check.

## 6. Rollback
- **Database:** `supabase/rollback/rollback_m7_data_integration.sql`, then
  `supabase migration repair --status reverted 20261212000030`.
  - Tested by `scripts/test_rollback.sh m7`: every fingerprint equals a clean 1-29 install, the rollback is
    audited, batches are kept, a second run refuses, and re-applying passes 18/18.
- **App:** promote the previous Vercel deployment. No data depends on the app version.
