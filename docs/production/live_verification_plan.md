# Live verification plan: Supabase Auth, PostgREST, Vault, Edge Functions (Deno), pg_cron, D18 and D19

**Status:** prepared, **not run**. Every step below touches the live central project `icoygxjegprsfnilrolq`, so each
one waits for the owner's explicit approval of the decision named in its row.

Why these must be checked live: the local tests use real PostgreSQL with every migration, but imitate the parts only
Supabase provides:
- Auth and PostgREST are imitated by HTTP stand-ins (`tests/ui/stand_in.mjs`; the runner tests' store fakes).
- Vault is a plain-text stub (`supabase/tests/local_stubs.sql`).
- The runner core runs under Node rather than Deno.
- pg_cron and pg_net do not exist locally.

## Order and dependencies

```
D18 expose api ──> D19 real-token test ──> D23 M4 ──> D24 M5 ──> D25 M6 (+Vault, Deno, pg_cron) ──> D26 M7 ──> first sync
   (no data)        (Auth, PostgREST, RLS,     (warehouse)  (reporting)   first gateway install(s) + smoke test before D25
                     MFA on migrations 1-20)
```

D18 and D19 can be done today, before any warehouse migration: they test the already-live migrations 1-20.

## D18: expose `api` (owner action in the dashboard; approval needed)

1. Project Settings → Data API → Exposed schemas: add `api`.
   - Leave `public` as is; it is empty by design.
   - **Never** add `app`, `org`, `integration`, `core`, `reporting` or `audit`.
2. Save. No SQL runs and no data changes.
3. **Verified by** the first request of the D19 run: "api schema is exposed through the Data API (no PGRST106)".
4. **Undo:** remove `api` from the list.

**What exposure opens:** the `api` views and RPCs become callable with the publishable key. RLS and the RPCs' own
checks decide the rest. Anonymous calls are refused; the D19 run proves this.

## D19: real-token test (owner runs it on their own computer; approval needed)

Fully scripted in `scripts/real_token_test.py`. It uses the project URL and the **publishable** key only, and refuses
secret keys. Steps:

```bash
pip install bcrypt
export SUPABASE_URL=https://icoygxjegprsfnilrolq.supabase.co SUPABASE_PUBLISHABLE_KEY=sb_publishable_...
python3 scripts/real_token_test.py prepare    # writes a SQL file: paste into SQL Editor (creates 3 temporary accounts)
python3 scripts/real_token_test.py run        # 50 checks (+3 for M7 once migration 30 is live); evidence file in docs/evidence/
python3 scripts/real_token_test.py teardown   # writes a SQL file: paste into SQL Editor (deletes the 3 accounts)
```

It proves, against real Supabase Auth and PostgREST with real JWTs:

| Area | Checks (abridged) |
|---|---|
| **Auth** | Wrong password refused; sign-out revokes the refresh token; a forged JWT is rejected; a JWT edited to claim `aal2` is rejected |
| **MFA** | Real TOTP enrolment, challenge, wrong code refused, correct code gives an `aal2` JWT with `totp` in `amr`; admin actions refused at `aal1` with `MFA_REQUIRED` |
| **PostgREST** | `api` exposed; anonymous access refused; SQLSTATE mapping (`PT403`, `PT404`) |
| **RLS** | Pending account sees nothing. Executive sees organizations but no sync log, quarantine or audit log, and cannot write. Role comes from `profiles`, not editable metadata. Activation and deactivation take effect immediately on existing tokens |
| **M7 (after D26)** | Overview readable by Super Admin without MFA; no Vault id, password or full key in it; Executive refused |

**Pass:** exit code 0 and the evidence file shows `failed=0`.
**After a pass:** Authentication, Roles and RLS move from "Implemented" to "Tested" in the README. TOTP MFA must be
enabled in Authentication settings (it is on by default).

## Vault (with D25)

The local stub stores secrets in plain text, so encryption is verified only live. After the first
`admin_configure_connection`, in the SQL Editor as the owner:

```sql
-- 1. at rest the secret column is ciphertext (expect a base64-looking value, not readable text)
select name, left(secret, 16) || '…' as stored_prefix, length(secret) from vault.secrets where name like 'omnispace_sync_%';
-- 2. no copy anywhere else (the audit entry must say "stored in Vault (not logged)")
select details from audit.audit_log where action = 'connection.configured' order by id desc limit 1;
select count(*) from integration.sync_log where message || details::text ~* '(sb_publishable_|eyJ)';   -- expect 0
-- 3. only the worker can read it back
set role authenticated; select integration.connection_credentials(1::smallint);   -- expect: permission denied
reset role;
```

**Pass:** the secret is unreadable at rest, the audit entry holds no password, and `authenticated` cannot read it back. Nobody types or pastes any part of the password for this check.

## Edge Function (Deno) (with D25)

The runner logic (`runner.ts`, `source.ts`, `db.ts`) is tested under Node: 37/37 runner checks plus the 57 UI checks
through the real runner. These steps verify the Deno runtime itself and `index.ts`:

1. `supabase functions deploy sync-runner --no-verify-jwt`, then set the secret `SYNC_RUNNER_TOKEN`.
2. **Without the token:** `curl -i -X POST https://<ref>.supabase.co/functions/v1/sync-runner` must return **403** `{"error":"forbidden"}` (`index.ts` checks its own token in constant time).
3. **With the token, before any connection is enabled:** must return **200** with `"organizations": []` (nothing is
   due).
4. **Function logs** (Dashboard → Edge Functions → sync-runner → Logs) show no stack traces and no secrets.
5. **Undo:** delete the function.

## pg_cron + pg_net (with D25, after the manual Edge Function run is good)

1. Enable `pg_cron` and `pg_net`. Run `supabase/deploy/schedule_sync_runner.sql`; its token is read from Vault.
2. **Check that the job exists and is active:**
   `select jobid, schedule, active from cron.job where jobname = 'omnispace-sync-runner';`
3. **About 15 minutes later:**
   - `select status_code, created from net._http_response order by created desc limit 5;` shows three 200s about 5
     minutes apart;
   - `select * from cron.job_run_details order by start_time desc limit 5;` shows `succeeded`.
4. **Undo:** `select cron.unschedule('omnispace-sync-runner');`

## PostgREST behaviours the app relies on (checked with D19, and again after D26)

| App behaviour | Local proof | Live proof |
|---|---|---|
| `schema("api")` profile headers | UI tests (stand-in) | D19 first request |
| A JSON boolean RPC argument (`p_enabled`) reaches PostgreSQL as boolean | UI test "disable/enable KPOP" | after D26: disable/enable on the Data Integration screen, then `select is_enabled from org.org_connection` |
| `in.(…)` filter on `v_sync_log.event`, `order`, `limit`, `offset` | UI tests | after D26: Data Integration lists runs |
| `PT403 MFA_REQUIRED` reaches supabase-js as `error.message = 'MFA_REQUIRED'` | UI test (step-up dialog) | D19 "admin action refused with MFA_REQUIRED" |
| supabase-js TOTP QR code renders | UI test (QR image decodes) | after D26: Sync Now as a Super Admin without a factor |
