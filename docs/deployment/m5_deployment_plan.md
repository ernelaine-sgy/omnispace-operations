# Deployment plan: Milestone 5 (reporting layer), migrations 26 to 28

Target: central project `icoygxjegprsfnilrolq`.

**Status: waiting for the owner's explicit approval (D24). Nothing in this plan has been run against the live project.**

**Depends on M4:** deploy only after M4 (migrations 21 to 25, D23) is live and its live checks have passed.

## 1. What changes

| Migration | Creates | Touches existing objects |
|---|---|---|
| 26 `reporting_daily_summaries` | Summary tables `daily_org_channel`, `daily_product_sales`, `daily_returns`, `daily_expenses`; functions `reporting.rebuild`, `reporting.refresh_changed`, `reporting.rebuild_all` (worker only) | Grants `usage` on schema `reporting` to `omnispace_worker` |
| 27 `reporting_views` | Views `daily_adjustments`, `v_daily_kpis`, `v_target_vs_actual`, `v_channel_share_monthly`, `v_channel_share_monthly_company`, `v_inventory_current`, `v_quarantine` (all `security_invoker`) | none |
| 28 `reporting_olap_and_access` | View `reporting.v_olap_sales`; function `api.olap` (`security invoker`); RLS and read policies on the 4 tables; 5 `api` views | Grants `usage` on schema `reporting` and `execute` on `api.olap` to `authenticated` |

**Totals** (local install):
- 4 tables, 13 views (8 `reporting` and 5 `api`), 4 functions, 12 indexes and 4 policies;
- the tables are empty until the first refresh;
- every foreign key has an index.

**Dependencies:**
- **On M4:** reads `core` facts and dimensions, `integration.changed_date`, `integration.quarantine_record`,
  `org.organization`, `app.is_active()`.
- **On M5:** nothing yet.

The M4 rollback refuses to run while M5 is installed.

## 2. Expected database impact

**No existing table is altered, and no data is moved.**
- Summary tables fill only when `reporting.refresh_changed()` runs. The sync runner (M6) calls it after each load.
- On first deployment there is nothing to refresh, because the warehouse is empty.

**Permissions:**
- **Signed-in users:**
  - gain `usage` on schema `reporting` and `select` on its tables and views, filtered by RLS (active users only);
  - gain `execute` on `api.olap`, which refuses inactive users (`PT403 NOT_ACTIVE`).
- **Writes:** no write grant to `authenticated` anywhere. Not even a Super Admin can edit a summary directly
  (tested).
- **Worker:** `omnispace_worker` gains `execute` on `refresh_changed` and `rebuild_all` only. It is still NOLOGIN.
- **Anon:** gains nothing.

**The browser app** gains five read-only `api` views and `api.olap`. No existing `api` object changes.

**Expected advisor results:**
- **Security:** no new warnings. All views are `security_invoker`, and `api.olap` is not `SECURITY DEFINER`.
- **Performance:** INFO "unused index" for the 12 new indexes until data flows.

## 3. Before applying
1. **M4 is live** and its live verification is recorded in `docs/evidence/m4_live_supabase.md`.
2. **Amendment A1 is Approved** (done 2026-12-13). M5 implements its reporting rules: cost coverage, margin over costed net sales, and
   NULL instead of 0.
3. **Fingerprint the live database** with `scripts/schema_fingerprint.sql`. It must equal the "migrations 1-25"
   reference in `docs/evidence/reference_fingerprints.txt`, ignoring categories that differ only by server-version
   formatting (PG 17 live vs PG 16 local); those are investigated, not assumed equal.

## 4. Applying
Apply one at a time, in order, with the exact repo contents. Stop at the first error; a failed migration rolls itself
back.
- `20261212000026_reporting_daily_summaries`
- `20261212000027_reporting_views`
- `20261212000028_reporting_olap_and_access`

## 5. Live verification checks (recorded in `docs/evidence/m5_live_supabase.md`)
1. **Migration history:** `list_migrations` shows versions 26 to 28.
2. **Live test suites:**
   - `supabase/tests/live/m1_live.sql` to `m5_live.sql`, run through the SQL tool.
   - Each rolls itself back and reports `LIVE_Mx_RESULT passed=.. failed=0`.
   - Expected:

     | Suite | Checks |
     |---|---|
     | M1 | 127 (with M5 installed it also covers the `reporting` tables and expects `api.olap` in the allow-list) |
     | M2 | 74 |
     | M3 | 84 |
     | M4 | 49 |
     | M5 | 51 |
   - M4 and M5 assume an empty warehouse, which is true until the first real sync.
3. **Fingerprints:** equal the "migrations 1-28" reference.
4. **Nothing leaked:** after the live tests roll back, every summary and fact table holds 0 rows, the changed-date
   queue is empty, and no test auth users remain.
5. **Advisors:** security (no new warnings) and performance (INFO unused-index entries only).
6. **Browser path:** signed in on Vercel as the Super Admin, `api.v_daily_kpis` returns 0 rows without error, and
   `api.olap('{organization}', '{net_sales}', 'group', <dates>)` returns `{"rows": [], ...}`. This is a real-token
   check of the new objects, separate from D19.

## 6. Rollback
- `supabase/rollback/rollback_m5_reporting.sql`, one transaction, run as owner. Then
  `supabase migration repair --status reverted 20261212000026 20261212000027 20261212000028`.
- **Tested locally:** `scripts/test_rollback.sh m5`.
  - Installs 1-28, loads warehouse rows and refreshes summaries, then rolls back.
  - Every fingerprint category equals a clean install of 1-25.
  - The rollback is audited, batches are kept, and a second run is refused.
  - Re-applying 26-28 passes M5 again (51/51).
- **Data impact:** only the summary tables are lost. They are derived: after re-applying M5,
  `reporting.rebuild_all(org)` rebuilds them from the warehouse. Facts, batches, quarantine and audit rows are untouched.
- **To remove both milestones:** run the M5 rollback first, then the M4 rollback. The M4 script enforces this order.

## 7. What stays outstanding after M5 is live
- **D19:** the real-token test of authentication and RLS (`scripts/real_token_test.py`). Not replaced by local tests.
- **D18:** exposure of `api` in the Data API settings. The browser-path check in step 5.6 depends on it.
Both remain listed as outstanding in the README until their own evidence exists.
