# OmniSpace Operations — Phase 7 Hardening, Backup & Recovery Runbook

## 1. Architecture & Security Controls (Phases 1–7)
- **Database isolation (`icoygxjegprsfnilrolq`):**
  - `public` schema is kept empty; only `api` is exposed to PostgREST.
  - All `api.v_*` views use `security_invoker = true` so underlying Row-Level Security (`app.can_access_org(org_key)`) applies to every query.
  - `store_user` accounts are restricted to a single `org_key` and start inactive (`is_active = false`) until a Super Admin (`aal2`) approves them.
  - Super Admin write RPCs are gated by `app.admin_gate()` (requiring verified TOTP MFA `aal2` while `require_admin_mfa = true`) and logged to immutable `audit.audit_log`.
  - Source sync passwords remain in Supabase Vault (`integration.connection_credentials` is restricted to `omnispace_worker`).
  - `api.v_quarantine_masked` masks PII/secrets (`email`, `phone`, `address`, `customer_name`, `password`, `token`, keys) as `***`.

## 2. Backup, Restore & Replay Recovery
1. **Database Backups / PITR:**
   - Supabase automated daily backups (and Point-in-Time Recovery if enabled on Pro) protect `core`, `reporting`, `app`, `org`, `collab`, `governance`, and `audit`.
   - Restore test procedure: restore snapshot to a staging branch/project, run `supabase/tests/phase2_to_6_regression.sql`, and verify `api.v_compliance_summary` and `api.v_daily_kpis`.
2. **Idempotent ETL Replay (Zero Duplicates):**
   - `core.fact_sales_line`, `core.fact_returns`, `core.fact_inventory_snapshot`, `core.fact_expenses`, and `core.fact_targets` enforce unique business-key constraints.
   - API pulls use composite `(updated_at, key)` checkpoints and watermarks; CSV uploads use `idempotency_key` on `integration.sync_batch`; quarantined rows can be replayed via `api.admin_review_quarantine(..., 'request_replay')`.
   - After any replay or recovery, `reporting.refresh_changed()` rebuilds affected `(org_key, date_key)` summaries atomically inside a single transaction.

## 3. Operational & Accessibility Checklist
- **Charts & UI:** Apache ECharts (`components/EChartBox.js`) provides responsive resize handling, `role="img"` `aria-label` descriptions, synchronized tooltips, and exact-value fallback tables.
- **Forecasting Boundaries:** `loader/forecast_job.py` evaluates baselines (`seasonal_naive_7`, `moving_avg_14`) with rolling-origin backtesting (`MAE`, `WAPE`, `bias`, 80% coverage) and requires explicit human approval (`api.review_reorder_recommendation`) before any reorder action.

## 4. Phase 1–7 Migration Inventory (Live on `icoygxjegprsfnilrolq`)
- Migrations `01`–`29`, `31`–`33`: Foundation, Auth/MFA, Sync Foundation, Warehouse (`core`), Reporting (`reporting` + `api.olap`), Sync Runner, ZPU Approval.
- Migrations `40`–`42`: Phase 1 (Semantic Layer, Profit Bridge & Drill-Through, Decision Support & Action Center).
- Migration `43`: Phase 2 (Store Accounts RLS, Account Monitoring, Collaboration & Data Requests, Data Quality Issues, Risk & Compliance).
- Migration `44`: Phase 4 (Saved OLAP Queries, Returns OLAP view).
- Migration `45`: Phase 5 (Forecasting Runs, Prediction Intervals, Reorder Recommendations).
- Migration `46`: Phase 6 (Masked Quarantine View, Idempotent CSV Import).
