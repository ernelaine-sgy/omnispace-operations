# Deployment plan: Milestone 6 (sync runner): migration 29, Edge Function, schedule

Target: central project `icoygxjegprsfnilrolq`.

**Status: waiting for the owner's explicit approval (D25). Nothing here has been run against the live project.**

**Depends on:** M4 (D23) and M5 (D24) live. Useful only once at least one organization has installed the gateway and
passed `scripts/gateway_smoke_test.py`.

## 1. What changes
| Part | Creates | Touches existing objects |
|---|---|---|
| Migration 29 | Table `integration.sync_watermark` (RLS; active users read). 9 worker-only functions (`due_connections`, `connection_credentials`, `record_capability`, `next_window`, `open_batch`, `record_cursor`, `finish_batch`, `finish_run`, `mark_stale`). 3 Super Admin RPCs (`api.admin_configure_connection`, `api.admin_set_connection_enabled`, `api.admin_request_sync`) | `org.org_connection`: 4 new nullable columns and 1 check constraint (no data rewritten; the table has 3 rows). Role membership: `grant omnispace_worker to postgres` |
| Edge Function `sync-runner` | `index.ts`, `runner.ts`, `source.ts`, `db.ts` | none |
| Secret | `SYNC_RUNNER_TOKEN` (Edge Function secret), and the same value in Vault as `sync_runner_token` | none |
| Schedule | pg_cron job `omnispace-sync-runner`, every 5 minutes (`supabase/deploy/schedule_sync_runner.sql`) | enables pg_cron and pg_net |

## 2. Expected impact
**Database:**
- The new columns are nullable and existing rows are unchanged.
- The connections stay disabled until a Super Admin configures and enables each one.

**Security:**
- **Super Admin RPCs** need MFA (`aal2`) and are audited. The password is stored in Vault and never written to a row,
  an audit entry or a log (tested).
- **Rejected inputs:** secret keys, service_role JWTs, non-Supabase endpoints, malformed e-mails and short
  passwords.
- **`connection_credentials`** is executable by the worker only. Not even a Super Admin can read a password back.
- **The worker** stays NOLOGIN. `postgres` gains membership so the Edge Function can `SET LOCAL ROLE omnispace_worker`
  for every statement.

**Load:**
- Every 5 minutes, one HTTP call to the Edge Function. Most runs find nothing due and return in well under a second.
- A due organization costs one page per entity when nothing changed.
- The first backfill pages through everything since 2024 within the 400-page / 120-second budget and continues on the
  next ticks.

**Expected advisor results:**
- **Security:** none new. The `api` RPCs are SECURITY DEFINER with an empty search_path and `admin_gate()`, the same
  pattern as the existing admin RPCs.
- **Performance:** INFO for 1 new index.

## 3. Before applying
1. M4 and M5 are live and their live checks have passed.
2. Fingerprint the live database. It must equal the "migrations 1-28" reference in
   `docs/evidence/reference_fingerprints.txt`.
3. At least one organization has installed 010, 020 and 030, created its sync account, and passed
   `scripts/gateway_smoke_test.py` from your computer.

## 4. Applying
1. Apply `20261212000029_sync_runner_support`.
2. Deploy the Edge Function `sync-runner` (Supabase CLI: `supabase functions deploy sync-runner --no-verify-jwt`).
   The function checks its own token, so the Supabase JWT check is off.
3. Generate a 48-character random token. Set it as the function secret `SYNC_RUNNER_TOKEN`, and store the same value
   in Vault (step 2 of `schedule_sync_runner.sql`).
4. In the app (or SQL as the Super Admin with MFA), run `api.admin_configure_connection` for the first organization,
   then `api.admin_set_connection_enabled`.
5. **Before scheduling,** invoke the function once by hand (POST with the token) and check the response and the evidence below.
6. Schedule with `schedule_sync_runner.sql`.

## 5. Live verification (recorded in `docs/evidence/m6_live_supabase.md`)
1. **SQL tests:** `supabase/tests/live/m1_live.sql` to `m6_live.sql` all report `failed=0`:

   | Suite | Checks |
   |---|---|
   | M1 | 129 (the watermark table adds two per-table checks) |
   | M2 | 74 |
   | M3 | 84 |
   | M4 | 49 |
   | M5 | 51 |
   | M6 | 49 |

   M4 and M5 need an empty warehouse, so run them **before** the first real sync.
2. **The first manual run returns** `organizations: [{ok: true}]` for the enabled organization, and the database shows:
   - batches closed as succeeded, or partial where rows were quarantined;
   - checkpoints and watermarks set;
   - `reconciliation` rows for each synced day, with no unexplained `mismatch` (ProSportsGear's withheld lines
     explain its differences);
   - `api.v_daily_kpis` returns rows;
   - `org_connection.status = 'ok'`.
3. **Nothing leaks:** `select count(*) from integration.sync_log where message || details::text ~* '(eyJ|sb_publishable_|<the password>)'`
   is 0.
4. **After scheduling:** `cron.job` shows the job active, `net._http_response` shows 200s every 5 minutes, and the
   connection's `last_success_at` moves about every 60 minutes.
5. **Advisors:** no new security warnings.

## 6. Rollback
1. Unschedule with `select cron.unschedule('omnispace-sync-runner')`, then delete the Edge Function.
2. Run `supabase/rollback/rollback_m6_sync_runner.sql`, then `supabase migration repair --status reverted 20261212000029`.
   - Tested locally by `scripts/test_rollback.sh m6`: every fingerprint equals a clean install of 1-28, and
     re-applying passes M6 again.
   - It drops the watermarks and the four connection columns. Vault secrets are kept; delete them by hand if wanted.
   - Facts, batches, checkpoints and logs are kept.

## 7. Still outstanding after M6
- **D19:** the real-token test.
- **D18:** `api` exposure.
- Each organization's gateway install and smoke test.
