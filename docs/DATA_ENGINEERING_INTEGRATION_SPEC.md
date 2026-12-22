# OmniSpace Operations — Data Engineering & Organization Integration Specification

**Status:** As-Built Engineering Baseline (Phases 1–7) · December 2026  
**Central Project:** `icoygxjegprsfnilrolq`

---

## 1. Four-Project Architecture & Ownership
OmniSpace Operations runs as a **4-project Supabase architecture**:
- **Three independent source OLTP projects:** `ZPU Computers PH (ZPU)`, `ProSportsGear PH (PSG)`, `KpopHAVEN PH (KPOP)`.
- **One central OLAP & governance project (`icoygxjegprsfnilrolq`):** Hosts the integration gateway, warehouse, reporting marts, decision support, collaboration, and governance layers.
- Source databases remain authoritative. OmniSpace never holds owner/dashboard access to store projects and never mutates store operational data.

## 2. Integration Interfaces (Pull + Optional Push + CSV)
1. **Scheduled API Pull (Baseline):**
   - Stores install `010_*_change_tracking.sql`, `020_omnispace_api_adapter.sql` (`omnispace_api`), and `source_side/030_omnispace_sync_access.sql` (`omnispace_sync` gateway).
   - Central runners (`warehouse-sync.yml` + `central-sync.yml` or `sync-runner` Edge Function + `pg_cron`) authenticate via publishable key + dedicated non-human sync user (`omnispace_sync.allowed_user`, password stored in Supabase Vault).
2. **Real-Time Webhooks (Optional Push):**
   - For low-latency events (orders, stock changes), stores can push signed webhooks while keeping scheduled pulls and daily reconciliation as the recovery baseline.
3. **CSV import of business facts: removed (migration 58).**
   - `api.admin_import_csv_rows` let a Super Admin load sales, returns, expenses, targets and stock from a file, so central figures could differ from an organization's own books with no trace at the source. Facts now come only through the loader; a missing day is fixed by a `replay` run of `warehouse-sync.yml`.

## 3. Central Database Schemas (As Built)
`public` is intentionally kept **empty**; **`api`** is the only schema exposed to PostgREST (`security_invoker = true` views and `SECURITY DEFINER` RPCs).

| Schema | Purpose |
|---|---|
| `app` | Profiles (`super_admin`, `executive`, `store_user` with `org_key`), preferences, `system_settings`, notifications |
| `org` | Organization registry, `org_connection` (Vault secret IDs), `source_system`, `org_capability`, `connection_check` |
| `integration` | `sync_batch`, `sync_checkpoint`, `sync_watermark`, `sync_log`, `raw_record` (30d retention), `quarantine_record`, `reconciliation` |
| `core` | Star/galaxy warehouse: `dim_date`, `dim_organization`, `dim_channel`, `dim_order_status`, `dim_customer`, `dim_product` snowflake, `fact_sales_line`, `fact_returns`, `fact_inventory_snapshot`, `fact_expenses`, `fact_targets`, `fact_adjustment` |
| `reporting` | Incremental daily marts (`daily_org_channel`, `daily_product_sales`, `daily_returns`, `daily_expenses`), `v_daily_kpis`, `v_olap_sales`, `saved_olap_query` (the forecast tables were removed by migration 63) |
| `decision` | Rules (`insight_rule`), detected exceptions (`insight`), `action`, and append-only `action_event` |
| `collab` | Parent–store `thread`, `message`, `shared_document`, and `data_request` (RLS-scoped by `org_key`) |
| `governance` | `dq_issue` and `control_check` (compliance score); `risk_item` was removed by migration 63 |
| `audit` | Immutable, append-only `audit_log` |

## 4. Reliability, Quality & Security Controls
- **Incremental Watermarks & Checkpoints:** Composite `(updated_at, key)` cursors (`COLLATE "C"`).
- **Quarantine & Masking:** Invalid records are quarantined without failing healthy rows; `api.v_quarantine_masked` masks PII/secrets (`email`, `phone`, `address`, `customer_name`, `password`, `token`, keys) as `***`.
- **Reconciliation:** `integration.reconcile` compares loaded warehouse totals against source `control_totals` within `reconciliation_tolerance_php` (₱1.00).
- **Tenant Isolation & MFA:** `app.can_access_org(org_key)` enforces single-store RLS for `store_user` accounts; `app.admin_gate()` enforces TOTP MFA (`aal2`) for Super Admin writes.

## 5. Contract v1.4 Handoff Template (When Ready to Expand)
When requesting missing store-specific fields (suppliers, pre-orders, release dates, sizes/colors) or webhooks from store developers:

> Hi team,
>
> Our automated Contract v1.3 integration is live. To unlock the store-specific analytics tabs (suppliers, pre-orders/release dates, and size/color variant matrices) and optional real-time event pushes, we would like to coordinate a **Contract v1.4** update with your developers.
>
> Specifically, we need:
> 1. Read-only fields/endpoints for the missing v1.4 attributes (documented per store in OmniSpace **Organizations** and **Collaboration → Data Requests**).
> 2. Updated anonymized JSON samples and schema notes for validation in staging before production rollout.
> 3. Optional signed webhook support for order, inventory, and product updates alongside the scheduled pull.
>
> Please let us know when your team is ready to review the v1.4 field list so we can open a tracked request in OmniSpace.
>
> Thanks,
> OmniSpace Super Admin
