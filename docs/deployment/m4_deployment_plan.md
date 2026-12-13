# Deployment plan: Milestone 4 (warehouse), migrations 21 to 25

Target: central project `icoygxjegprsfnilrolq`.

**Status: waiting for the owner's explicit approval (D23). Nothing in this plan has been run against the live project.**

## 1. What changes

| Migration | Creates | Touches existing objects |
|---|---|---|
| 21 `warehouse_settings` | 3 settings rows: `reconciliation_tolerance_php = 1.00`, `raw_retention_days = 30`, `require_unit_cost = false` | Replaces `app.validate_setting` (same keys as migration 8, plus `require_unit_cost`) |
| 22 `core_dimensions` | 17 dimension and lookup tables, view `core.dim_organization`, 1,827 `dim_date` rows, Unknown/Unmapped members | Adds trigger `trg_org_members` on `org.organization` (after insert only) |
| 23 `core_facts` | 6 fact tables, `core.source_control_total`; `integration.reconciliation`, `changed_date`, `raw_record` | none |
| 24 `warehouse_loader` | 21 functions in `integration`, executable by `omnispace_worker` only | none |
| 25 `warehouse_access` | RLS on all 28 new tables, read policies, view `api.v_reconciliation` | Grants `usage` on schema `core` to `authenticated` and `omnispace_worker` |

**Totals** (measured on the local install):
- 28 tables, 23 functions and 85 indexes;
- about 3 MB including the date dimension;
- every new foreign key has an index;
- every fact table is empty until a sync runs.

## 2. Expected database impact

**No data is migrated or rewritten**, and no existing table is altered.
- The trigger on `org.organization` takes a brief lock on a 3-row table.
- `validate_setting` is replaced in place.

**Users:**
- **Sign-in, roles, MFA and audit:** unchanged. The M1 to M3 suites pass unchanged after migrations 21–25, except two
  M1 checks updated on purpose:
  - the seeded settings list now includes the three warehouse settings;
  - "no tolerance invented" became "tolerance is PHP 1.00 per 22.6".
- **Vercel app:** unaffected. It reads `api` only; the one addition is `api.v_reconciliation`.

**Security:**
- RLS is on for every new table.
- The browser has no write grant anywhere in `core`.
- Raw records are Super Admin only.
- `load_page` is executable by `omnispace_worker` only, and that role is still NOLOGIN.

**Expected advisor results:**
- **Security:** no new warnings. The existing "leaked password protection disabled" WARN remains.
- **Performance:** new INFO "unused index" entries for the new indexes until data flows. No unindexed foreign keys
  (checked locally: 0).

## 3. Before applying
1. **Owner decision on each amendment** in `docs/system-documentation-amendments.md`. Migrations 21 to 23 implement all
   three, so each must be **Approved** (or the migrations changed first) before deploying:
   - A1, missing cost: migrations 21, 23 and 24;
   - A2, Processing status and the return-line key: migrations 22 and 23;
   - A3, the Unmapped channel: migrations 22 and 24.
   Approving only A1 while deploying A2 and A3 is not allowed.
   **Done:** A1, A2 and A3 were approved by the owner on 2026-12-13 (documentation only).
2. **Fingerprint the live database**, read-only: run `scripts/schema_fingerprint.sql` through the SQL tool and keep the
   output. It must equal the local "migrations 1–20" fingerprint, which proves the live database is the tested
   starting point.
3. **Back up.** M4 is additive and has a tested rollback, but a dump is the safety net if something unexpected
   happens. Optional on the Free plan:
   - with the Supabase CLI, run `supabase db dump --linked -f pre_m4_schema.sql` and
     `supabase db dump --linked --data-only -f pre_m4_data.sql`;
   - store both files outside the repo, because the data dump contains user e-mails.

## 4. Applying
Apply the migrations one at a time, in order, each as its own transaction, with the exact file contents from the repo:
- `20261212000021_warehouse_settings`
- `20261212000022_core_dimensions`
- `20261212000023_core_facts`
- `20261212000024_warehouse_loader`
- `20261212000025_warehouse_access`

Stop at the first error. A failed migration rolls itself back, and nothing after it is applied.

## 5. Live verification checks (all recorded in `docs/evidence/m4_live_supabase.md`)
1. **Migration history:** `list_migrations` shows versions 21 to 25.
2. **Live test suites:**
   - `supabase/tests/live/m1_live.sql`, `m2_live.sql`, `m3_live.sql` and `m4_live.sql`, run through the SQL tool.
   - Each rolls itself back and reports `LIVE_Mx_RESULT passed=.. failed=0`.
   - Expected: M1 119, M2 74, M3 84, M4 49. M1 now also checks every `core` table: anon is denied, and a signed-in
     user without a profile sees 0 rows.
   - M4 assumes an empty warehouse, which is true right after deployment.
3. **Fingerprints:** functions, policies, constraints, indexes and views equal the local install of migrations 1–25.
4. **Seed rows:**

   | Item | Expected |
   |---|---|
   | dim_date | 1,827 rows |
   | order statuses | 4 |
   | channels | 3 |
   | departments | 4 |
   | payment types | 5 |
   | expense groups | 6 |
   | settings values | as in migration 21 |
   | organizations with an Unknown customer and an Unmapped category | 3 |
5. **Nothing leaked into the warehouse:** after the live tests roll back, every fact table holds 0 rows and no test
   auth users remain.
6. **Advisors:** security (no new warnings) and performance (only INFO unused-index entries).
7. **App smoke check:** the Super Admin can still sign in on Vercel, and `api.whoami()` returns super_admin.

## 6. Rollback
- `supabase/rollback/rollback_m4_warehouse.sql`, one transaction, run as owner. Then remove the five version rows with
  `supabase migration repair --status reverted 20261212000021 … 20261212000025`.
- **Tested locally** by `scripts/test_rollback.sh m4`:
  - install 1–25 and load warehouse rows;
  - roll back;
  - every fingerprint category equals a clean install of 1–20;
  - the rollback is audited, sync batches are kept, and a second run is refused;
  - re-applying 21–25 passes M4 again.
  The fingerprint itself was shown to detect both the M4 install and a one-setting change to a single function.
- **If M5 is also installed**, run `rollback_m5_reporting.sql` first; the M4 rollback refuses to run while the
  reporting layer exists (guard added after the first review).
- **What a rollback loses:** warehouse rows only. They are derived data, rebuilt by a backfill sync after re-applying
  M4. Sync batches, logs, quarantine and audit rows are kept, because they are append-only.

## 7. Commitments for what comes next
**Reporting layer (next milestone): built to 20.7 exactly**, plus the A1 rules.
- **Daily summary tables:** `daily_org_channel`, `daily_product_sales`, `daily_returns` and `daily_expenses`.
- **Views:**
  - `v_channel_share_monthly` and `v_channel_share_monthly_company`;
  - `v_inventory_current` and `v_quarantine`;
  - `daily_adjustments`, `v_daily_kpis` and `v_target_vs_actual`.
- **OLAP:** the allow-listed OLAP function with modes group, rollup and cube.
- **Rules:**
  - Sales tables count Completed orders only.
  - Each sales summary also carries net sales of costed lines, so margin and cost coverage follow A1.
  - All of it is built from `core` facts only, never from the organizations' databases.

**Inventory:**
- Historical inventory reporting stays unavailable until an adapter sends real daily snapshots. Both approved adapters
  answer `inventory_snapshots` with `PT501` today.
- No history is manufactured from current stock.
- `v_inventory_current` shows the latest real snapshot only, and is empty until one exists.

**Regression:**
- The approved adapters and baseline are never edited (`baseline/SHA256SUMS` is checked after every run).
- M1 to M4, the mutation checks and the end-to-end adapter test are rerun after every change, and evidence is saved.
