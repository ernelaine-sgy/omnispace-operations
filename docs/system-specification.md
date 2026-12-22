# OmniSpace Operations — System Engineering, BI/OLAP & ETL Monitoring Specification

**Audience:** Engineering, Data Engineering, Security Review, and Project Owners  
**Status:** Authoritative design specification and loophole audit against the repository at commit `f520ba9` + frontend screens  
**Scope:** End-to-end architecture across all browser screens, BI/OLAP semantics, Super Admin ETL management, inbound/outbound data monitoring, security controls, and open loopholes that must be closed before production sign-off.

---

## 1. System Boundary, Roles & Non-Negotiable Security Rules

OmniSpace Operations is a **read-only parent-company analytics platform** consolidating data from three independent organizations (**PSG** / ProSportsGear PH, **KPOP** / KpopHAVEN PH, and **ZPU** / ZPU Computers PH — currently `ZPU_PENDING`).

### 1.1 Architectural Boundaries
- **Source Isolation:** OmniSpace never writes to any organization's operational database. Reads occur strictly over read-only source gateways (`source_side/030_omnispace_sync_access.sql` + contract v1.3 adapters `omnispace_api`).
- **Central Schema Separation (`icoygxjegprsfnilrolq`):**
  - `public`: **Intentionally empty.** Never place tables, views, or functions here.
  - `api`: **Sole browser-exposed schema** (`security_invoker` views and `SECURITY DEFINER` RPCs with pinned `search_path = ''`).
  - `app`: `profiles`, `system_settings`.
  - `org`: `organization`, `org_connection` (Vault secret reference only), `org_capability`, `connection_check`, `source_system`.
  - `integration`: `sync_batch`, `sync_checkpoint`, `sync_watermark`, `sync_log`, `quarantine_record`, `raw_record`, `reconciliation`, `changed_date`.
  - `core`: Conformed & snowflaked dimensions (`dim_*`, `category_map`, `fx_rate`) and 6 fact tables (`fact_sales_line`, `fact_returns`, `fact_inventory_snapshot`, `fact_expenses`, `fact_targets`, `fact_adjustment`) + `source_control_total`.
  - `reporting`: Pre-aggregated daily marts (`daily_org_channel`, `daily_product_sales`, `daily_returns`, `daily_expenses`) and KPI/OLAP views (`v_daily_kpis`, `v_target_vs_actual`, `v_channel_share_monthly*`, `v_inventory_current`, `v_olap_sales`).
  - `audit`: Append-only `audit_log` (`UPDATE`, `DELETE`, `TRUNCATE` blocked by privileges and triggers).

### 1.2 Role & Session Matrix (Fail-Closed)
Role authority lives exclusively in `app.profiles`—never in JWT `user_metadata` or `app_metadata`.

| Actor | Session Requirement | Allowed Surfaces | Denied Surfaces |
|---|---|---|---|
| `anon` | Unauthenticated | `/login` only | All `api.*` views/RPCs, all app routes |
| `authenticated` (inactive) | `is_active = false` or `archived_at IS NOT NULL` | Own profile status via `api.whoami()` ("Awaiting approval") | All dashboards, OLAP, integration, admin functions |
| `executive` | `is_active = true` | `Dashboard`, `Organizations`, `BI Analytics`, `OLAP Explorer` (+ Ready Reports), `Settings` (own preferences only) | `audit_log`, `sync_log`, `quarantine_record`, `raw_record`, all `admin_*` RPCs, user/connection/setting writes |
| `super_admin` (aal1) | `is_active = true`, `aal != 'aal2'` | Read access to all Executive views + `Data Integration`, `Users`, `Activity Logs`, `Settings` | All `admin_*` mutating RPCs while `require_admin_mfa = true` (`PT403 MFA_REQUIRED`) |
| `super_admin` (aal2) | `is_active = true`, `aal = 'aal2'` | Full read + all audited `admin_*` RPCs (cannot deactivate or demote self) | Direct SQL writes bypassing `api.*` / audit triggers |
| `omnispace_worker` | `NOLOGIN`, `SET LOCAL ROLE` inside `sync-runner` | Ingestion functions (`open_batch`, `load_page`, `advance_checkpoint`, `finish_batch`, `reconcile`, `refresh_changed`) | `app.profiles`, `app.system_settings`, `audit.audit_log` reads, any `DELETE` on facts/logs |

---

## 2. Complete Screen-by-Screen Specification (What Must Be Shown)

Every screen in the application must expose a clear data-source indicator (`Warehouse` vs `Demo data` preview when live M4–M6 are pending), `Asia/Manila` business dates, explicit unavailable/not-tracked disclosures (never substituting `0` for `NULL`), and role-appropriate actions.

### 2.1 Executive & Super Admin Analytics Screens

#### A. `/dashboard` — Company-Wide Operations Overview
1. **Data Freshness ("Data as of") Strip:** Per-organization card (`PSG`, `KPOP`, `ZPU_PENDING`) showing registry status (`approved` / `provisional` / `pending`), connection state (`ok`, `paused`, `never_synced`, `error`), and last successful sync timestamp. Failure of one organization must preserve last-known-good data for all others.
2. **Headline KPI Cards (over selected date range):**
   - **Net Sales** (with completed order count and total units; qualified if any organization lacks discount tracking).
   - **Average Order Value** (`Net Sales / Distinct Completed Orders`, plus Gross Sales and Tracked Discounts).
   - **Gross Profit & Gross Margin %** (computed **only over costed lines** per Amendment A1, with **Cost Coverage %** shown directly alongside; displays `Not tracked` if 0% costed).
   - **Operating Profit** (`Gross Profit - Operating Expenses` over costed scope, alongside Expenses and Refunds).
3. **Daily Net Sales Trend Chart:** Bar/area time series by Manila business date (`full_date`) with tooltip breakdown (`Net Sales`, `Orders`).
4. **Organization Comparison Table:** Side-by-side comparison (`PSG`, `KPOP`, `ZPU_PENDING`) showing Registry Status, Net Sales, Distinct Orders, AOV, Gross Margin %, Cost Coverage %, and Refunds—with deep links to `/organizations?org=<code>`.
5. **Latest Monthly Targets (`api.v_target_vs_actual`) & Company Channel Share (`api.v_channel_share_monthly_company`):** Monthly target vs actual attainment % and Walk-in / Online / Unmapped revenue & order shares summing to 100%.

#### B. `/organizations` — Organization Registry & Deep-Dive
1. **Registry Selector Cards:** All organizations (`PSG`, `KPOP`, `ZPU_PENDING`) with industry, HQ city, registry status badge, registry notes, and sync cadence.
2. **Pending-Organization Guard (`ZPU_PENDING`):** Explicit banner explaining why connection, capabilities, and sync are locked (`D9` — 9 open source decisions).
3. **Per-Organization Deep Dive (for active/connected orgs):**
   - Source system identity (`system_code`, contract version `1.3`), last sync timestamp, and entity checkpoint count.
   - Organization KPIs (Net Sales, Orders, Units, Gross Profit & Margin w/ Cost Coverage %, Discounts, Refunds & Returned Units, Operating Expenses, Operating Profit).
   - Daily sales trend sparkline.
   - Monthly Targets vs Actual table.
   - Monthly Channel Mix (`Walk-in`, `Online`, `Unmapped`).
   - Current Inventory Snapshot (`api.v_inventory_current`): SKU, Product, Stock Status (`In stock`, `Low stock`, `Out of stock`), On Hand, Reorder Level, 30-day Units Sold, Days of Inventory, Suggested Replenishment, Cost Basis, Inventory Value—showing an explicit D10 empty-state explanation until stores emit snapshots.

#### C. `/bi-analytics` — Cross-Organization BI & Performance Matrix
1. **Global Filters:** Date range (`7d`, `30d`, `90d`, `365d`), Organization selector (`All` or specific org), Currency (`PHP` base / `USD` converted via daily `core.fx_rate`).
2. **Profitability & Cost Coverage Matrix (Amendment A1):** Explicit side-by-side columns (`Net Sales`, `Costed Sales`, `Cost Coverage %`, `COGS`, `Gross Profit`, `Gross Margin %`) preventing apples-to-oranges comparisons between costed (`PSG` partial, `ZPU` full) and uncosted (`KPOP` 0%) organizations.
3. **KPI Health Banding (linked to `app.system_settings` thresholds):** Visual status indicators using `margin_good_pct`, `margin_watch_pct`, `return_rate_good_pct`, and `return_rate_watch_pct`.
4. **Category & Payment Method Breakdown (`api.olap`):** Top categories by Net Sales, Orders, and Gross Margin; payment method mix and AOV.
5. **Target Attainment & Low/Out-of-Stock Alerts:** Cross-org target scorecard and actionable inventory exceptions, with one-click deep links to `/olap-explorer`. *Moved on 22 Dec 2026 to avoid repeating other pages: each organization's targets, sales channels and stock are on `/organizations`, and this month's targets and stock to act on are on the Executive Dashboard.*

#### D. `/olap-explorer` (+ `?tab=reports`) — Multidimensional OLAP & Ready-Made Reports
1. **Allow-Listed Query Builder (`api.olap`):**
   - **16 Dimensions across 6 hierarchies:** Organization (`organization`), Product (`department -> category -> subcategory -> product`, plus `brand`), Channel (`channel -> platform`), Time (`year -> quarter -> month -> day`), Location (`region -> province -> city`), Payment (`payment_method`).
   - **14 Measures:** Sales (`net_sales`, `gross_sales`, `discounts`, `taxes`, `shipping`, `total_collected`), Volume (`orders`, `units`, `lines`, `avg_order_value`), Cost (`cogs`, `gross_profit`, `gross_margin_pct`, `cost_coverage_pct` automatically attached whenever any cost measure is selected).
   - **OLAP Operations:** `Group`, `Roll-up` (hierarchical subtotals + grand total), `Cube` (all subtotal combinations), **Slice & Dice** (cascading multi-value filter picker), **Drill-down / Roll-up** (click-to-drill with breadcrumbs and company-to-org drill), and **2–3D Pivot** (backed strictly by a database `CUBE` query; subtotals never summed in the browser).
2. **Row Semantics (`FR-26`):** `GROUPING()` flags (`_is_total`) strictly separate subtotal rows (`All <dim>`) from genuine NULL attribute values (`(blank)`).
3. **Ready-Made Reports Tab (`4.5.1`):** All 9 standard executive reports (7 executable inline, 1 cross-org/category dice opening in Explorer, 1 stock coverage report gated on inventory snapshot availability).
4. **Audited CSV Export (`FR-28`) & Report Run History (`FR-29`):** Formula-injection-safe CSV export capped by `export_row_limit`, writing an audit/egress record on every download.

---

### 2.2 Super Admin Operations, ETL & Monitoring Screens

To eliminate blind spots ("no loopholes"), the Super Admin panel must provide full observability and control over **both data coming in (Ingestion / ETL)** and **data getting out (Egress / Reporting / Exports)**.

#### E. `/data-integration` — ETL Control Plane & Inbound/Outbound Data Monitoring
1. **Pipeline Health Overview Banner (Inbound + Outbound at a glance):**
   - Organizations due/ok/paused/failing, active running batches, open quarantine count, today's reconciliation mismatches, and 24h outbound exports/queries.
2. **Tab 1 — Connections, Gateways & Sync Control (Inbound Source Layer):**
   - Organization registry & source systems (`PSG`, `KPOP`, `ZPU_PENDING`).
   - Connection controls: **Configure Connection** (endpoint, publishable key—strictly refusing `sb_secret_` / `service_role` keys, sync email, password stored in **Supabase Vault**), **Enable / Pause**, **Test Connection (`org.connection_check`)** showing HTTP status & latency ms, and **Sync Now** (`api.admin_request_sync`).
   - **Capability Snapshot Viewer (`org.org_capability`):** Inspect captured contract version, timezone, currency, `order_time_precision`, `tax_basis`, `discount_basis`, and supported entities per organization to detect source schema/capability drift.
   - **Entity Checkpoints & Watermarks (`v_sync_checkpoints`, `integration.sync_watermark`):** Per-source, per-entity composite cursor `(cursor_updated_at, cursor_key)` and `scanned_until`.
3. **Tab 2 — Batch Execution, Backfill & Logs (Inbound Control Plane):**
   - **Sync Batches (`v_sync_batches`):** Filterable by org, entity, `run_type` (`incremental`, `backfill`, `replay`), and `status` (`queued`, `running`, `succeeded`, `partial`, `failed`, `cancelled`), showing window `[updated_since, updated_until]`, received/accepted/rejected/processed counts, `failure_code`, and duration.
   - **Admin ETL Actions (must be MFA `aal2` + audited):**
     - **Trigger Backfill / Window Replay:** Queue a bounded window `[since, until]` for a specific org + entity without corrupting normal forward checkpoints.
     - **Retry Failed/Partial Batch** & **Cancel Queued/Stuck Batch** (respecting one-active-batch-per-source-entity constraint).
     - **Safe Batch Reversal (D6):** Auditable reversal that removes/reverses inserted facts and restores prior versions—never an unlogged `DELETE`.
   - **Sync Log Stream (`v_sync_log`):** Real-time operational logs (`info`, `warn`, `error`) filterable by batch ID, org, level, and event, with secret-key redaction.
4. **Tab 3 — Staging, Quarantine & Data Quality (Inbound Validation Gate):**
   - **Quarantine Queue (`v_quarantine`):** Filter by `open`, `replay_requested`, `resolved`, `discarded`; inspect rejected payload JSON and validation reason codes (`DISCOUNT_EXCEEDS_GROSS`, `NEGATIVE_UNIT_COST`, `PII_DETECTED`, `OUT_OF_CALENDAR`, etc.).
   - **Review Actions:** `Request Replay`, `Cancel Replay`, `Resolve` (note ≥ 3 chars), `Discard` (note ≥ 3 chars).
   - **Raw Staging Inspector (`integration.raw_record`):** Read-only inspection of landed payloads with status (`loaded`, `unchanged`, `deleted`, `rejected`) and 30-day retention counter (`purge_raw_records`).
5. **Tab 4 — Reconciliation & Warehouse Integrity (Inbound Verification):**
   - **Daily Control Total Reconciliation (`v_reconciliation`):** Compare `source_control_total` (`control_lines`, `control_net_sales`) against `core.fact_sales_line` (`loaded_lines`, `loaded_net_sales`) per org and Manila business date against `reconciliation_tolerance_php` (`PHP 1.00`), with ability to trigger `reconcile(org, dates)` or inspect changed dates (`integration.changed_date`).
   - **Warehouse Adjustments, Category Map & FX Rates:** Controlled Super Admin management of `core.fact_adjustment` (append-only signed corrections with mandatory reason), `core.category_map`, and `core.fx_rate` (`D11`).
6. **Tab 5 — Outbound Data & Egress Monitor ("Data Getting Out"):**
   - **Data Egress Ledger:** Unified view of every outbound data movement leaving OmniSpace:
     - CSV Exports (`FR-28`): user, timestamp, screen (`OLAP Explorer`, `Activity Logs`, `Reconciliation`), filter signature, row count, currency, status (`completed` / `truncated_at_limit` / `blocked`).
     - Report Runs (`FR-29`): user, ready-made report or ad-hoc OLAP request, dimensions/measures, date bounds, row count, execution latency ms, status.
     - Data API / RPC Rejections: failed queries (`PT403`, `PT400`, rate-limit hits, invalid dimension/measure attempts).
   - **Dual-Loader Status Note:** If the external GitHub Actions loader (`loader/actions_sync.py` -> `omnispace_wh`) is run in parallel with `sync-runner`, surface its latest run link/status so admins never mistake an `omnispace_wh` run for a `core.*` warehouse load.

#### F. `/users` — User Management & Access Governance
- Search & filter by role (`executive`, `super_admin`) and status (`active`, `inactive`, `archived`).
- View `created_at`, `last_sign_in_at`, and current role from `api.list_users()`.
- **Activate / Deactivate** (`api.admin_set_user_active`) and **Assign Role** (`api.admin_set_user_role`), strictly blocking self-modification (`CANNOT_MODIFY_SELF`) and requiring `aal2` MFA.

#### G. `/activity-logs` — Immutable Audit Trail
- Read-only ledger from `api.v_audit_log` covering logins/activations, role changes, connection updates, sync requests, quarantine reviews, batch reversals, setting updates, adjustments, FX/mapping edits, and outbound exports/reports.
- Filter by actor type (`super_admin`, `system`, `worker`), organization, action, result, and date range; inspect full JSON `details`; export formula-safe CSV (itself logged as an `export.audit_log` event).

#### H. `/settings` — Preferences & Allow-Listed Platform Governance
- **Personal Preferences (`api.update_my_preferences`):** Full name, display currency (`PHP`/`USD`), theme, timezone, default date range.
- **Platform Settings (`api.admin_update_setting`, MFA `aal2`):** All 12 validated keys (`workspace_name`, `base_currency` locked to `PHP`, `sync_interval_minutes`, `reconciliation_tolerance_php`, `export_row_limit`, `raw_retention_days`, `default_date_range`, `margin_good_pct`, `margin_watch_pct`, `return_rate_good_pct`, `return_rate_watch_pct`, `require_admin_mfa`) pre-populated from `api.v_system_settings`.

---

## 3. End-to-End Data Flow (Inbound & Outbound)

```mermaid
flowchart LR
  subgraph Sources["Organization Databases (Read-Only Gateways)"]
    PSG["PSG (030 Gateway)"]
    KPOP["KPOP (030 Gateway)"]
    ZPU["ZPU_PENDING (Blocked by D9)"]
  end

  subgraph Ingest["Inbound ETL & Control Plane (omnispace_worker)"]
    CRON["pg_cron (5m) -> sync-runner Edge Function"]
    BATCH["integration.sync_batch + sync_checkpoint"]
    RAW["integration.raw_record (30d) + sync_log"]
    VAL["Contract v1.3 + PII + Calendar Validation"]
    QUAR["integration.quarantine_record"]
  end

  subgraph WH["Core Warehouse & Marts"]
    CORE["core.dim_* + core.fact_* + core.fx_rate"]
    RECON["integration.reconciliation vs control_totals"]
    RPT["reporting.daily_* + v_daily_kpis + v_olap_sales"]
  end

  subgraph Egress["Data API & Outbound Monitoring (api schema)"]
    API["api.v_* Views + api.olap + Admin RPCs"]
    UI["Next.js App (Executive & Super Admin)"]
    EGRESS["Outbound Ledger: CSV Exports (FR-28) + Report Runs (FR-29) + audit_log"]
  end

  PSG --> CRON
  KPOP --> CRON
  CRON --> BATCH --> RAW --> VAL
  VAL -->|invalid| QUAR
  VAL -->|valid| CORE
  CORE --> RECON
  CORE --> RPT --> API --> UI
  UI -->|queries & CSV exports| EGRESS
  QUAR -->|Super Admin replay| BATCH
```

---

## 4. BI & OLAP Accounting Rules (Zero Analytical Loopholes)

1. **Cost Basis (Amendment A1):** `unit_cost = NULL` with `cost_basis = 'not_tracked'` is valid (e.g., `KPOP` 0% costed, `PSG` partially costed). `NULL` must **never** coerce to `0.00`. Any view/query displaying `cogs`, `gross_profit`, or `gross_margin_pct` must compute over costed lines only and always emit `cost_coverage_pct`.
2. **Discount Basis:** `discount_basis = 'not_tracked'` sets `discount_amount = 0.00` as unknown, not verified zero; UI must flag affected revenue as a *before-discount estimate*.
3. **Distinct Orders:** Multi-line orders count once (`COUNT(DISTINCT source_order_id)`), never by order-line count.
4. **Additivity & Ratios:** Ratios (`gross_margin_pct`, `cost_coverage_pct`, `avg_order_value`, `return_rate_pct`, `attainment_pct`) and pivot subtotals are **always** computed by the database (`sum(num) / sum(den)` or `CUBE`/`ROLLUP`), never averaged or summed from child rows in the browser.
5. **Subtotal vs Blank (`FR-26`):** `GROUPING()` boolean flags (`<dim>_is_total`) distinguish roll-up totals from genuine `NULL` data values (`(blank)`).
6. **Time & Currency (`FR-31`, `D11`):** All business dates use `Asia/Manila`; storage is `PHP`; USD display uses `core.fx_rate` (latest rate on or before business date) and discloses the rate date/source.

---

## 5. Loophole & Gap Register (Current Codebase Audit)

Auditing the current repository reveals the following concrete gaps between the current code and a zero-loophole production system:

| ID | Severity | Area | Current Gap / Loophole | Required Remediation |
|---|---|---|---|---|
| **L1** | **Critical** | Live Deployment (`D18`, `D19`, `D23`–`D25`) | `api` schema is not exposed in Supabase Data API; migrations `21`–`29` and `sync-runner` are tested locally only; `real_token_test.py` has not run. | Expose `api`, apply M4–M6 migrations + `sync-runner`, run `real_token_test.py` and `gateway_smoke_test.py`. |
| **L2** | **Critical** | Dual ETL Architecture | Both `supabase/functions/sync-runner` (writing to `integration.*` / `core.*`) and `loader/` (GitHub Actions writing to `omnispace_wh.*`) exist independently. The UI reads `api.*` (`core`/`reporting`), not `omnispace_wh.*`. | Designate `sync-runner` -> `core`/`reporting` as the single production warehouse path (or unify `loader/` to call `integration.load_page` / target `core`), so operations and UI never diverge. |
| **L3** | **High** | Outbound Egress Monitoring (`FR-28`, `FR-29`) | CSV exports in [OlapExplorer.js](file:///c:/Users/cupca/OneDrive/Documents/GitHub/omnispace-operations/components/olap/OlapExplorer.js) and [ActivityLogsScreen.js](file:///c:/Users/cupca/OneDrive/Documents/GitHub/omnispace-operations/components/ActivityLogsScreen.js) happen purely in the browser without logging to `audit.audit_log` or a `report_run` table; `LIMITS.csvRows` is hardcoded to `20000` instead of reading `app.system_settings.export_row_limit`. | Add `api.log_export(...)` + `api.log_report_run(...)` (or `integration.report_run` / `audit.audit_log` events), enforce `export_row_limit` from settings, and surface an Outbound Egress tab in `/data-integration`. |
| **L4** | **High** | Missing `api.*` Read & Admin Control Surfaces | Several existing tables have no `api.*` views or admin RPCs yet: `app.system_settings` (Settings screen cannot pre-load live values), `org.connection_check`, `org.org_capability`, `integration.raw_record`, `core.fx_rate`, `core.category_map`, `core.fact_adjustment`, and user preferences in `api.whoami()`. | Add `security_invoker` views (`api.v_system_settings`, `api.v_connection_checks`, `api.v_org_capabilities`, `api.v_raw_records`, `api.v_fx_rates`, `api.v_category_map`, `api.v_adjustments`), include profile preferences in `api.whoami()`, and add audited Super Admin RPCs for backfill, batch retry/cancel/reversal (`D6`), FX/mapping updates, and adjustments. |
| **L5** | **High** | Quarantine Replay Execution | `api.admin_review_quarantine` marks rows `replay_requested`, but no on-demand Super Admin RPC or automated replay step in `sync-runner` executes a replay batch to close `replayed_in_batch`. | Implement replay-batch dispatch in `sync-runner` + `api.admin_trigger_replay` / `api.admin_trigger_backfill`. |
| **L6** | **High** | Source Onboarding & FX (`D9`, `D10`, `D11`, `D17`, `D21`) | `ZPU` has 9 unresolved decisions (`D9`); `source_side/030` is not installed in live `PSG`/`KPOP` projects; inventory snapshots return `PT501` (`D10`); `core.fx_rate` has no live feed (`D11` — UI USD mode uses a static `58.50` preview constant); automated PII scanning on quarantine payloads (`D17`) is open; `PSG` code is provisional (`D21`). | Close owner decisions `D9`, `D11`, `D21`; install gateways after staging validation; wire `core.fx_rate` into `api.v_fx_rates` & UI USD conversion; add PII assertion tests. |
| **L7** | **Medium** | Retention & Legacy Code Hygiene (`D20`) | `sync_log`, `sync_batch`, and `quarantine_record` have no retention/archival schedule (`D20`); legacy unused components ([Dashboard.js](file:///c:/Users/cupca/OneDrive/Documents/GitHub/omnispace-operations/components/Dashboard.js), [OrgDashboard.js](file:///c:/Users/cupca/OneDrive/Documents/GitHub/omnispace-operations/components/OrgDashboard.js), [data.js](file:///c:/Users/cupca/OneDrive/Documents/GitHub/omnispace-operations/lib/data.js), [summary.js](file:///c:/Users/cupca/OneDrive/Documents/GitHub/omnispace-operations/lib/summary.js)) referencing old `api_<org>` schemas remain in the repo. | Define `D20` retention policy and remove or archive legacy `api_<org>` client files. |
| **L8** | **Medium** | Env Var Naming Drift & Live Settings Wiring | [.env.example](file:///c:/Users/cupca/OneDrive/Documents/GitHub/omnispace-operations/.env.example) declares `NEXT_PUBLIC_SUPABASE_ANON_KEY`, whereas [supabase.js](file:///c:/Users/cupca/OneDrive/Documents/GitHub/omnispace-operations/lib/supabase.js) reads `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY`. | Standardize on `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` in `.env.example` (or accept both with publishable preferred). |

---

## 6. Recommended Implementation Order to Close All Loopholes

1. **Database & API Closure Migration (`30_admin_monitoring_and_egress.sql`):**
   - Expose `api.v_system_settings`, `api.v_connection_checks`, `api.v_org_capabilities`, `api.v_raw_records`, `api.v_fx_rates`, `api.v_category_map`, `api.v_adjustments`, `api.v_report_runs`.
   - Extend `api.whoami()` with user display preferences (`display_currency`, `theme`, `timezone`, `default_date_range`).
   - Add audited `SECURITY DEFINER` RPCs: `api.log_export`, `api.log_report_run`, `api.admin_trigger_backfill`, `api.admin_cancel_batch`, `api.admin_reverse_batch` (once `D6` row-history rule is finalized), `api.admin_upsert_fx_rate`, `api.admin_upsert_category_map`, `api.admin_create_adjustment`.
2. **Sync Runner Closure (`supabase/functions/sync-runner`):**
   - Log every `org.connection_check` latency/result, execute `replay_requested` and `backfill` batches, and reconcile automatically after loads.
3. **Frontend Wiring Closure:**
   - Wire CSV exports (`FR-28`) and report runs (`FR-29`) to `api.log_export` / `api.log_report_run`, read live `export_row_limit` and `fx_rate`, and add the **Outbound Egress**, **Raw Staging**, **Capabilities & Checks**, **Backfill/Reversal**, and **FX/Adjustments** views to `/data-integration` and `/settings`.
4. **Live Cutover & Verification (`D18`–`D25`):**
   - Expose `api`, apply M4–M6 + migration 30, run `real_token_test.py` and `gateway_smoke_test.py`, and verify end-to-end with a real MFA-enrolled Super Admin session.
