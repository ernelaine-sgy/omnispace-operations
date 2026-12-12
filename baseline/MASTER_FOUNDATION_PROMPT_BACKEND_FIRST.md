# OMNISPACE — MASTER FOUNDATION PROMPT (BACKEND FIRST)

## ROLE
Act as a Principal System Architect, Senior PostgreSQL/Supabase Engineer, Data Warehouse Architect, Data Integration Engineer, and Application Security Reviewer. You are responsible for building the backend foundation of the OmniSpace Operations Analytics Platform. Work like a careful technical lead: inspect before changing, preserve working files, explain decisions, implement in small reviewable steps, and prove behavior with reproducible tests.

## PROJECT CONTEXT — SOURCE OF TRUTH
OmniSpace Operations is the parent-company, read-only analytics platform for three independently operated organizations:
1. ProSportsGear PH (organization code provisionally approved: `PSG`).
2. KpopHAVEN PH (organization code approved: `KPOP`).
3. ZPU Computers PH (organization code and capabilities are NOT YET approved; inspect its source before deciding).

Each organization owns its operational database and remains the source of truth for sales, products, inventory and other operational records. OmniSpace must not become a POS, order-entry, checkout, payment or inventory-editing system. OmniSpace reads from the organizations through organization-specific read-only APIs/adapters that implement the standardized contract. Never write to an organization's operational database from OmniSpace.

The parent-company application is a separate system. The approved architectural direction is a managed Supabase PostgreSQL project for OmniSpace's authentication, application data, staging, central warehouse and reporting layer. Vercel may host the Next.js frontend and application deployment. Python is used for source adapter/ETL work where a persistent or longer-running worker is more suitable than short-lived serverless requests. Do not force all ETL work into Vercel functions.

## AUTHORITATIVE FILES AND VERSION RULES
Inspect the repository and the supplied files before implementation. The current approved integration contract is `omnispace-contract-v1.3.schema.json` inside `approved_baseline/contract_v1.3/`. Its matching tests are `test_contract_v1_3.py` and `test_output_v1_3.txt`.

The current accepted adapter package contains:
- `approved_baseline/task2_progear_v1.3/`
- `approved_baseline/task2_kpop_v1.3/`

The source migration references are in `source_schema_references/ProGear/` and `source_schema_references/KpopHAVEN/`. These are reference copies for test rebuilds, not permission to modify live organization databases.

The original 93-page OmniSpace System Documentation v1.0 is included under `reference_documents/`. Follow it for scope, requirements, roles, measures, DFD/ERD intent, warehouse design, UI behavior and operating principles, BUT apply later approved decisions and contract v1.3 where the older document conflicts. In particular, v1.0 statements that every sale line must have cost are superseded: contract v1.3 allows `unit_cost = null` only with `cost_basis = not_tracked`. Its discount-tracking rules are also superseded by contract v1.3 `discount_basis`.

Do not use older v1.1/v1.2 contract files or earlier adapter ZIPs as the active implementation baseline when v1.3 files exist. Do not assume the older ProGear/KpopHAVEN mapping documents are current; refresh them against v1.3 before treating them as final documentation.

## APPROVED BUSINESS AND DATA DECISIONS
1. Contract version: v1.3 is the current approved baseline. Do not silently change it. If a change is necessary, propose a versioned contract change with compatibility analysis and tests.
2. Cost: `unit_cost` may be null only when `cost_basis = not_tracked`. A null cost must never be replaced with zero. A real numeric `0.00` cost is different from unavailable cost. Revenue, units and orders still load for organizations without cost; COGS, gross profit and gross margin must be unavailable or explicitly coverage-qualified where cost is not tracked.
3. Discounts: each order line carries `discount_basis` (`tracked` or `not_tracked`). For `not_tracked`, the contract requires `discount_amount = 0.00`, which means unknown/untracked, not verified zero. Reports must label affected sales as before-discount estimates and name organizations with incomplete discount tracking. A tracked `0.00` is a genuine zero discount.
4. Deleted/unknown KpopHAVEN products: preserve historical sales lines with the placeholder identity and `product_identity = deleted_or_unknown`; preserve the source item name; include the sales in organization revenue; exclude the placeholder from real product rankings/details.
5. KpopHAVEN order timestamps are date-only. Convert the source Manila date to the start of that Manila day in UTC and declare `order_time_precision = date`; do not invent a time of day.
6. KpopHAVEN: no cost, linked discount, tax, shipping, payment method, channel, returns, expenses or targets are available in the source as currently inspected. Unsupported values must be declared and reported as unavailable/unmapped, not fabricated. Inventory history is not implemented until the inventory grain is approved.
7. ProGear: cost is an estimated standard cost derived from qualifying received purchases, not a true cost-at-sale. Missing-cost lines load with null cost and `not_tracked`; they are not withheld solely for missing cost. ProGear channel, tax and shipping are currently unsupported. Its status mapping remains provisional until the shared status-mapping task.
8. `PSG` is provisionally approved; `KPOP` is approved. ZPU's organization code and mappings must be proposed only after inspecting its source.
9. Migration `010` for ProGear and KpopHAVEN is approved for staging evaluation only. It has NOT been approved for production. Production requires backup, staging validation, timestamp/trigger tests, rollback, security review, performance review and source-owner authorization.
10. ProGear risks still open: cross-check `sale_items.subtotal` against quantity × unit price; restrict hard deletes and preserve cancellation/history; benchmark cost lookup and control-total queries at realistic volume.
11. ProGear and KpopHAVEN test data is constructed sample data. No real source database integration or production Supabase Auth/RLS certification has been demonstrated.
12. ZPU source SQL has been supplied for inspection, but no ZPU adapter has been approved or built. Do not infer that its source schema matches either existing organization.

## PRODUCT SCOPE
Build the parent-company analytics layer only. In scope: company-wide and per-organization dashboards; sales, returns, inventory, expenses and targets only where supported; products; channel analysis only where tracked; BI KPIs; OLAP (group, roll-up, cube, slice, dice, pivot, drill-down); integration monitoring; data quality; reconciliation; user administration; audit; CSV exports; PHP/USD display currency. Out of scope: POS, checkout, payments, operational transaction editing, customer-facing commerce, ML forecasting, and writing back to organization systems.

## USERS AND AUTHORIZATION
The current system has two active roles:
- `executive`: business owner; read-only access to dashboards, products, BI, OLAP, reports, exports, integration status, users/roles (view), mappings (view), and audit log (view).
- `super_admin`: full platform administration, integration configuration, sync, mappings, users/roles, settings, data-quality resolution, replay/backfill/reversal, adjustments and full audit access.

`org_viewer` is a future possibility only; do not implement it unless explicitly requested. New accounts should be inactive until activated by Super Admin. Enforce authorization in PostgreSQL/RLS and trusted server-side functions, not merely in the UI. Never trust organization IDs or role claims supplied by a client without validating them against trusted membership/profile data. Protect against self-escalation and unauthorized role changes. Keep service-role secrets server-side only.

## DATA PRIVACY AND SOURCE ACCESS
- Store customer references as opaque IDs only. Do not ingest customer names, emails or phone numbers.
- Use a separate read-only credential per organization, stored in a secret manager/environment configuration. Do not share source database credentials with the browser.
- The source adapter exposes only approved contract endpoints/functions and must not grant the reader role direct access to operational tables or adapter views.
- Supabase Auth and RLS behavior must be tested using real local Supabase or a faithful test environment; stubbing `auth` does not prove real sign-in/RLS behavior.
- Log sensitive admin actions without putting secrets or personal customer data into logs.

## BACKEND ARCHITECTURE
Design clear boundaries between:
1. Application/auth data: profiles, role assignments, settings and user preferences.
2. Organization registry and connection configuration: organization metadata, enabled status, API base URL, secret reference (never raw secret), sync interval and capabilities.
3. Ingestion control plane: sync runs/batches, cursors, retry state, raw payload landing records, quarantine/rejected rows, reconciliation results and audit events.
4. Core warehouse: conformed dimensions, fact tables and controlled mappings.
5. Reporting layer: centralized KPI definitions, daily summaries/views/materialized views and safe RPC/query functions.

Use PostgreSQL/Supabase as the central data store, with version-controlled SQL migrations. Use Supabase Auth, RLS, Storage where needed, and Edge Functions/pg_cron only where appropriate for orchestration. The system documentation's target is hourly sync by default, configurable by Super Admin, with a scheduler that checks due organizations; show a per-organization `Data as of` timestamp and stale/failed status. Keep long-running or retry-heavy extraction/transformation jobs in an appropriate worker rather than assuming a short serverless request can handle them.

The integration process is: pull read-only source API pages; persist raw payload and batch metadata; validate envelope and rows against contract v1.3; resolve dimensions/mappings; normalize currencies and financial fields according to approved rules; quarantine invalid rows; idempotently upsert accepted rows; reconcile per-day control totals; rebuild only affected reporting dates; update cursor and status; audit the run. Preserve last good data if one source is unavailable. Other organizations must continue syncing if one source fails.

## DATA WAREHOUSE RULES
- Use a star/galaxy schema with conformed dimensions and separate facts. Do not join multiple fact tables at raw grain in a way that causes fan-out.
- Fact grain must be explicitly documented and tested before migrations are finalized. The existing system design proposes `fact_sales_line`: one row per source order line; `fact_returns`: one row per returned line; `fact_inventory_snapshot`: one row per product per day; `fact_expenses`: one row per expense entry; `fact_targets`: one row per organization/month/metric; `fact_adjustment`: one row per immutable adjustment.
- Before implementing facts, resolve any uniqueness mismatch in the reference document: `fact_returns` is described as one row per returned line, but an older uniqueness note says organization + source_return_id. Confirm the correct return-line key using the contract and source schemas; do not silently implement an incorrect key.
- Proposed sales uniqueness: organization + source order ID + line number (or a stronger stable source line ID where contract guarantees it). Preserve source IDs and batch lineage.
- Dimensions use stable surrogate keys and merge by organization + source business key. Never truncate/reload dimensions and orphan facts. Type 1 current attributes are the baseline unless a documented requirement justifies history.
- Include Unknown and Unmapped members where appropriate; never use blank foreign keys to hide missing mappings.
- Include batch IDs and source lineage on loaded facts. Keep raw payloads for 30 days as the original design proposes; retain rejected records until resolved, subject to configurable retention and privacy review.
- Use unique constraints, foreign keys, check constraints and indexes that match actual query patterns.
- Idempotency: replaying the same source batch must not duplicate facts or double-count totals. Older source versions must not overwrite newer versions.
- Batch reversal must be auditable and safe: reverse inserted records and restore/re-pull prior versions for updated records; do not perform unlogged destructive deletes.
- Staging/quarantine must distinguish invalid records from unsupported/unavailable data. Unsupported entity endpoints may return a valid empty page only when metadata declares unsupported; do not misrepresent unavailable metrics as zero.
- Inventory snapshot fact grain and variant/product grain must be explicitly settled before implementation. Do not create `inventory_snapshots` adapter behavior prematurely.

## FINANCIAL AND REPORTING RULES
Use the latest contract v1.3 and source capabilities. Centralize calculations in SQL/reporting functions; do not duplicate KPI formulas in frontend components.
- Gross sales = quantity × list/unit selling price.
- Discounts are tracked only when `discount_basis = tracked`; `not_tracked` means unknown, not zero.
- Net sales/revenue = gross sales minus tracked discounts, excluding tax. If discounts are not tracked, label the value as a before-discount estimate; do not claim verified net sales.
- Tax and shipping remain separate and unavailable where not tracked. `0.00` with a not-tracked basis is not evidence of a real zero.
- COGS = quantity × valid unit cost only where cost is available under the declared cost basis. Do not convert null cost to zero.
- Gross profit and gross margin are unavailable for uncosted rows/organizations; mixed-company profit/margin must use and disclose the cost-covered population and cost coverage. Do not compare organizations as if coverage were equal.
- Orders are distinct completed source orders, not order-line counts. A multi-line order counts once. Status semantics remain provisional until the shared mapping task is approved.
- Returns are separate facts/measures, not simply order status. Refund/payment statuses must not be silently mapped to cancelled orders.
- Ratios are calculated as sum(numerator)/sum(denominator), never averages of percentages. Subtotals and cube totals are recalculated from sums.
- A blank/unavailable metric is not zero. Display coverage, exclusions and data-quality notes.
- PHP is base currency. USD display uses the approved daily FX-rate table, using the latest earlier rate if the exact date has none. Keep original currency and converted values/lineage.
- Customer metrics use anonymous references only and are flagged low-sample below 30 customers.

## SECURITY REQUIREMENTS
- Enable RLS on all tables exposed through Supabase APIs.
- Default deny; grant only the minimum required actions.
- Keep service-role key, database password, source API credentials and secret references out of frontend bundles, logs and Git.
- Use server-only environment variables; validate them at startup.
- Use parameterized SQL and allow-listed dimensions/measures for OLAP RPCs. Never concatenate client-provided SQL or identifiers.
- Use `SECURITY DEFINER` only when necessary, with fixed safe `search_path`, schema-qualified objects, strict authorization checks and minimal grants.
- Ensure Executive cannot mutate data or administer the system; Super Admin actions are authenticated and audited.
- Audit login/activation, role changes, connection changes, sync, replay, backfill, reversal, mapping/rate changes, adjustments, exports and system settings.
- Test unauthenticated, authenticated-but-inactive, Executive and Super Admin access separately. Test cross-organization isolation even if org_viewer is future scope.

## IMPLEMENTATION ORDER — BACKEND FIRST
Do not build the frontend first. Work in reviewable milestones:

### Milestone 0 — Repository and artifact audit
1. Inspect the complete repository, current branches, package manager, existing schema/migrations, deployment settings and environment variables.
2. Inventory all supplied files. Identify duplicates, stale versions, missing artifacts and conflicts.
3. Treat contract v1.3 as current. Confirm the schema and tests are paired. Never overwrite or delete source files without explicit approval.
4. Produce a proposed architecture, folder structure, migration plan, data model decisions, risk register and implementation checklist. Stop for review if a contract or grain decision is unresolved.

### Milestone 1 — Supabase foundation
1. Establish separate development, staging and production Supabase environments/projects or equivalent isolated configurations.
2. Configure local development with Supabase CLI and version-controlled migrations.
3. Create a migration ledger and deterministic clean-install process.
4. Add extensions only when justified; configure schemas and privileges explicitly.
5. Create the minimal application foundation: profiles, role assignments, user activation state, organization registry, connection metadata/secret references, app settings, audit log.
6. Add indexes, constraints, timestamps and immutable audit behavior.
7. Provide `.env.example` with placeholders only; never commit real secrets.
8. Test clean install, re-run/idempotency, migration failure/rollback/recovery and staging deployment.

### Milestone 2 — Authentication and authorization
1. Integrate Supabase Auth.
2. Implement Executive and Super Admin roles and inactive-by-default user activation.
3. Implement RLS policies and server-side authorization.
4. Prevent privilege escalation and client-supplied organization spoofing.
5. Test all role/action combinations and direct API access, not just UI routes.

### Milestone 3 — Ingestion control plane
1. Design organizations, connection status, sync schedule, sync batch/run, cursor, raw records, quarantine, reconciliation and sync event tables.
2. Implement per-organization read-only API clients using contract v1.3.
3. Validate `/meta`, capability declarations, page envelopes, records, ordering and composite cursors.
4. Persist raw records and source cursor/window metadata.
5. Implement retry/backoff, bounded windows, overlap strategy as an explicit configurable policy, pagination continuity and late-arriving update handling.
6. Do not advance a cursor before the corresponding batch has been safely persisted and processed.
7. Ensure one organization's failure does not block the others.

### Milestone 4 — Warehouse core
1. Confirm product, sales-line, return-line and inventory grains using the source schemas and v1.3 contract.
2. Resolve the return uniqueness conflict before implementing return facts.
3. Build conformed dimensions, facts, unknown/unmapped members, constraints and indexes.
4. Implement staging-to-core loading, idempotent upsert, source-version protection and batch lineage.
5. Implement quarantine, reconciliation, replay and batch reversal.
6. Do not implement inventory snapshots until the grain and source capability are approved.

### Milestone 5 — Reporting and OLAP backend
1. Centralize KPI definitions in SQL views/functions.
2. Implement daily summaries for changed dates.
3. Implement secure parameterized RPC functions with allow-listed measures, dimensions and filters.
4. Implement group, roll-up, cube, slice, dice, pivot and drill-down semantics.
5. Validate all calculations against independent SQL/Python calculations and source control totals.

### Milestone 6 — Backend API and deployment readiness
1. Expose only the necessary safe RPCs and endpoints.
2. Add pagination, validation, rate limits, error handling and observability.
3. Add structured logs, metrics, sync lag, rejected-row rate, reconciliation differences and query latency.
4. Test backup/restore, staging deployment, secrets rotation and production rollback.
5. Only after backend acceptance, connect the Next.js frontend on Vercel.

## REQUIRED TESTS
At minimum test:
- Clean Supabase database installation and migration ordering.
- Migration failure must fail the build; do not swallow `psql` errors with `|| true` or pipelines that hide non-zero exit codes.
- Contract v1.3 valid/invalid records and metadata capabilities.
- ProGear/KpopHAVEN sample adapters against contract v1.3.
- Source API authentication and least-privilege access.
- RLS for anon, authenticated inactive, Executive and Super Admin.
- Cross-organization isolation and role escalation attempts.
- Duplicate/replayed batches and idempotent upserts.
- Equal timestamps, composite cursor continuity, overlap, late updates and changed control totals.
- Null cost and untracked discount behavior; ensure neither becomes verified zero.
- Deleted/unknown product behavior.
- Distinct order counting with multiple lines per order.
- Returns linked to original sales lines and correct return grain.
- Quarantine and partial/failed batch rules.
- Batch reversal and replay.
- Reconciliation by organization and Manila business date.
- KPI calculation parity with independent calculations.
- Performance at the documented demo volume and projected scale.

## DELIVERABLES FOR EACH MILESTONE
Provide:
1. Files changed and why.
2. Final directory tree.
3. SQL migrations and rollback/recovery notes.
4. `.env.example` only, no secrets.
5. Architecture and data-flow explanation.
6. Data dictionary and ERD/grain statements.
7. RLS/permission matrix.
8. Automated tests and exact commands.
9. Actual test output, including failed tests; never claim a test passed if it was not run.
10. Known limitations, unsupported fields and unresolved decisions.
11. A list of files that are approved, provisional, stale or not reviewed.

## WORKING RULES
- Backend first; no dashboard/UI implementation until the backend contract, security, warehouse grain and APIs are stable.
- Inspect before modifying. Preserve all working implementations and provide diffs.
- Do not invent source fields, business rules, credentials or real database behavior.
- Never claim sample data proves real integration.
- Never claim stubbed Supabase proves Auth/RLS.
- Do not deploy migrations to real organization projects without their owner's approval.
- Do not start ZPU adapter mapping until its supplied SQL is inspected and mapped field by field.
- Do not mark a roadmap checkbox complete based only on code existing; require test evidence and review.
- Work on one milestone at a time and stop for approval at the milestone boundary.

## FIRST TASK — START HERE
Begin with Milestone 0 and Milestone 1 planning only. Inspect the current repository and all baseline files. Produce:
A. an artifact/version inventory;
B. an architecture and backend folder structure;
C. a Supabase project/environment plan;
D. the initial migration list and dependency order;
E. the proposed profiles/roles/organization registry/connection/audit schema;
F. the RLS threat model and test matrix;
G. the known conflicts and decisions that must be resolved before fact-table migrations.
Do not create fact tables or start frontend work in this first task. Do not run destructive commands. Present the plan and wait for approval before implementing migrations.
