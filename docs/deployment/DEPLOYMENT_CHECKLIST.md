# OmniSpace deployment checklist (for the owner's review)

Nothing on this list has been done. Each box is ticked only after the owner approves that step **explicitly**, the
step is run, and its evidence file exists in `docs/evidence/`. Steps are in dependency order. Stop at the first failure
and use that step's rollback.

Detailed procedures:
- `docs/production/live_verification_plan.md`
- `docs/production/gateway_install_guide.md`
- `docs/production/first_sync_and_reconciliation.md`
- `docs/deployment/m4_deployment_plan.md` to `m7_deployment_plan.md`

## 0. Before anything
- [ ] The live project still matches the "migrations 1-20" fingerprint (`docs/evidence/reference_fingerprints.txt`).
- [ ] The local regression on the commit being deployed is all green (`docs/evidence/m7_local_run.txt`).
- [ ] Organization code for PSG confirmed (D21). It is checked on every sync.

## 1. D18: expose `api`. Approval: ☐ Owner: ______ Date: ______
- [ ] Data API → Exposed schemas: add `api` only.
- **Verify:** the first D19 check passes (no PGRST106).
- **Undo:** remove `api` from the list.

## 2. D19: real-token test. Approval: ☐
- [ ] `real_token_test.py prepare`, then paste the SQL, then `run`, then `teardown`, then paste the teardown SQL.
- **Verify:** exit 0, the evidence file shows failed=0, and the 3 temporary accounts are gone after teardown.
- [ ] README: Authentication, Roles and RLS change to "Tested".

## 3. D23: M4 warehouse (migrations 21-25). Approval: ☐
- [ ] Follow `m4_deployment_plan.md`.
- **Verify:**
  - live M1 to M4 suites report failed=0 on the **empty** warehouse;
  - the fingerprint equals 1-25;
  - advisors show nothing new.
- **Undo:** `rollback_m4` (tested).

## 4. D24: M5 reporting (migrations 26-28). Approval: ☐
- [ ] Follow `m5_deployment_plan.md`.
- **Verify:** the live M5 suite reports failed=0; the fingerprint equals 1-28.
- **Undo:** `rollback_m5` (tested).

## 5. Gateways (per organization; their consent and the owner's approval): PSG ☐ KPOP ☐
- [ ] The organization runs 010, 020 and 030, creates the sync user, allow-lists it, and exposes `omnispace_sync`
      only.
- [ ] Credentials are sent through the agreed secure channel. Never the secret key.
- [ ] Owner runs `gateway_smoke_test.py`.
- **Verify:** exit 0; private tables return 0 rows to the sync user.
- **Undo:** the organization deletes the allow-list row, or drops `omnispace_sync`.

## 6. D25: M6 sync runner. Approval: ☐
- [ ] Apply migration 29.
- [ ] Deploy the Edge Function with `--no-verify-jwt`.
- [ ] Set `SYNC_RUNNER_TOKEN` (48 random characters), and store the same value in Vault.
- **Verify:**
  - the live M6 suite reports failed=0;
  - a call without the token gets 403;
  - a call with the token and nothing enabled returns `organizations: []`;
  - the Vault check passes (ciphertext at rest; not readable by `authenticated`).
- **Do not schedule yet.**
- **Undo:** delete the function, then `rollback_m6` (tested).

## 7. D26: M7 screens (migration 30 + app). Approval: ☐
- [ ] Apply migration 30.
- [ ] Merge to `main` (Vercel production).
- **Verify:**
  - `m7_live.sql` reports passed=18 failed=0;
  - the fingerprint equals 1-30;
  - re-running the real-token test runs its 3 M7 checks and they pass.
- **Undo:** `rollback_m7` (tested), and promote the previous Vercel deployment.

## 8. First sync: first organization ☐, second organization ☐
- [ ] Configure on the screen (MFA), then enable, then run by hand until `more_pending` is false.
- [ ] Reconcile. Every day is a match or explained by withheld or quarantined lines. Quarantine reasons are only the
      expected ones.
- [ ] Dashboard spot check: three days equal the organization's own report within PHP 1.00.
- [ ] Cost is "Not tracked" (not ₱0) and channel is "Unmapped" wherever the store sends none.
- **Undo:** Disable on the card. Pulls stop at once.

## 9. Schedule (pg_cron). Approval: ☐
- [ ] Enable `pg_cron` and `pg_net`, then run `schedule_sync_runner.sql`.
- **Verify:**
  - `cron.job` is active;
  - three 200 responses arrive 5 minutes apart;
  - `last_success_at` advances about every 60 minutes.
- **Undo:** `cron.unschedule('omnispace-sync-runner')`.

## Still open after this list
- **D20:** retention for logs, batches and quarantine.
- **D9:** ZPU.
- **Later screens:** Organizations, BI Analytics, Report Center, User Management, Activity Logs, Settings.
