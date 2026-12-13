# First sync and reconciliation procedure (one organization at a time)

**Status:** prepared, not run. It starts only when all of the following hold:
- D18 and D19 have passed.
- M4 to M7 are applied live (D23, D24, D25, D26) and their live SQL tests report `failed=0`. The M4 and M5 live
  suites need an **empty** warehouse, so they run before this procedure.
- The organization has installed the gateway and the owner's `scripts/gateway_smoke_test.py` run exited 0
  (`docs/production/gateway_install_guide.md`).

**Principle:** the first sync is a controlled, manual, observed run for **one** organization. It is not scheduled until
it reconciles. Nothing in it can write to the organization's database: the gateway exposes two read-only functions.

## 1. Before (5 minutes)

| Check | How | Expect |
|---|---|---|
| Warehouse is empty | `select count(*) from core.fact_sales_line;` | 0 |
| Fingerprint equals the 1-30 reference | `scripts/schema_fingerprint.sql` vs `docs/evidence/reference_fingerprints.txt` | equal |
| Schedule not yet active | `select count(*) from cron.job where jobname = 'omnispace-sync-runner';` | 0 (or the job is inactive) |
| No other connection enabled | Data Integration screen | every card "Not configured" or "Paused" |

## 2. Configure, but do not enable yet

1. Sign in as the Super Admin and open Data Integration. Choose **Configure** on the organization's card.
2. Pass the MFA step-up, then enter the URL, the publishable key, the sync e-mail and the password received through the
   secure channel. The database refuses secret keys, service_role JWTs, non-Supabase URLs and short passwords.
3. **Check:** the card shows the masked key and "password stored in Vault". Run the Vault check in
   `live_verification_plan.md`.

## 3. Enable and run once by hand

1. Choose **Enable**. The status becomes "Never synced".
2. Invoke the Edge Function once by hand (owner, from a terminal; the token is never pasted into chat):
   `curl -s -X POST -H "Authorization: Bearer $SYNC_RUNNER_TOKEN" https://<ref>.supabase.co/functions/v1/sync-runner`
3. **Read the response:**
   - `"ok": true` with `"more_pending": true` means the backfill continues. It works in 45-day windows from 2024,
     within 400 pages or 120 s per run. Invoke again until `more_pending` is false.
   - `"ok": false` gives an `error_code`: **stop**, look the code up below, and fix the cause before retrying.

## 4. Reconcile (the sign-off)

Run as the owner in the SQL editor (or read on the Data Integration card):

```sql
-- every synced day, by status
select status, count(*) from api.v_reconciliation where org_code = '<ORG>' group by 1;
-- the days that differ, largest first
select control_date, control_lines, loaded_lines, control_net_sales, loaded_net_sales, diff_net_sales
from api.v_reconciliation where org_code = '<ORG>' and status <> 'match' order by abs(diff_net_sales) desc;
-- why rows were rejected
select entity, reason, count(*) from api.v_quarantine, jsonb_array_elements_text(reasons) reason
where org_code = '<ORG>' and status = 'open' group by 1, 2 order by 3 desc;
```

**Sign-off rule.** Every day is a `match` (within PHP 1.00), or its difference is fully explained by lines that the
adapter withholds or that the warehouse quarantined. Anything unexplained blocks the schedule.

**What to expect:**
- **ProSportsGear:** on the baseline data, 28 of 38 days match. The 10 days that differ are fully explained by 19
  Completed lines the adapter withholds (`DISCOUNT_ALLOCATION_REFUSED`).
- **ProSportsGear quarantine:** 81 lines and 1 control total, all carrying placeholder 2000-01-02/03 dates.
- **KpopHAVEN:** on the baseline data, every day matches and nothing is quarantined.
- **Live data will differ in size.** The pattern should not: only the reasons above should appear.

**Dashboard spot check:**
1. Pick three days.
2. Compare Dashboard → Net sales (organization filter, that day) with the organization's own sales report for the
   same day: Completed orders, in PHP.
3. Each pair must agree within PHP 1.00, apart from the explained lines.

**Cost and channel (amendments A1 and A3):**
- An organization without unit cost must show "Not tracked", **never ₱0**.
- An organization without channel data must show 100% "Unmapped".

## 5. Schedule

Only after the sign-off:
1. Run `supabase/deploy/schedule_sync_runner.sql` (the pg_cron checks are in `live_verification_plan.md`).
2. **Check:** the card shows "Up to date", the last sync time and the next scheduled sync (default every 60 minutes).

Then repeat sections 2 to 4 for the **second** organization. The schedule picks it up once it is enabled.

## Stop conditions and what they mean

| Code on the card | Meaning | Action |
|---|---|---|
| `AUTH_FAILED` | The sync e-mail or password was refused | Re-enter it (Configure), or ask the organization whether it rotated the password |
| `GATEWAY_DENIED` / `GATEWAY_MISSING` | The user is not on the allow-list, or `omnispace_sync` is not exposed or installed | The organization repeats gateway steps 3 to 6 |
| `ORG_CODE_MISMATCH` | The adapter reports a different organization code | **Stop.** The wrong project may be connected (D21 for PSG) |
| `CONTRACT_VERSION_UNSUPPORTED` | The adapter is not v1.3 | The organization re-runs the approved 020 |
| `SOURCE_UNREACHABLE` | No answer after retries (paused Free-plan project or wrong URL) | The organization restores the project; check the URL |
| `LOAD_ERROR`, `CURSOR_KEY_MISMATCH`, `RUNNER_ERROR` | A defect on the OmniSpace side | **Disable** the connection and keep the evidence. Report it; do not retry in a loop |
| Unexplained reconciliation difference | Data lost or double-counted | Disable the connection, investigate, and do not schedule |

**Immediate stop:** choose **Disable** on the card. No further pulls happen. The data already loaded stays, as a
read-only copy.

**Full undo:**
1. Unschedule.
2. Run the tested rollbacks in reverse order: `rollback_m7`, `rollback_m6`, `rollback_m5`, `rollback_m4`
   (`scripts/test_rollback.sh`).
3. Ask the organization to revoke the sync user.
