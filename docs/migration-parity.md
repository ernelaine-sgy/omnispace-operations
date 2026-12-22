# Migrations: repository and live central database

Checked read-only against the live central project (`icoygxjegprsfnilrolq`, `supabase_migrations.schema_migrations`)
on 22 Dec 2026. Migrations 58 to 61 were applied live on 22 Dec 2026 (versions 20261221222517, 20261221231703, 20261221235006 and 20261222001124). Migration 62 (masked customer names) is live too: the owner ran its file in the SQL editor on 22 Dec 2026, so it has no row in `schema_migrations` (see the table below). The live database was checked afterwards: the masked-name column, its checks, the `_apply` wrapper and the new Top Customers function are all in place. A migration is applied live only with the owner's approval.

## In the repository, not on the live database

| Migration | What it is | Note |
|---|---|---|
| 30 `admin_monitoring_and_egress` | Report-run ledger, export audit, backfill, FX and adjustment RPCs | Never applied. Migration 58 brings the export and report-run audit without it. The rest (backfill, cancel batch, FX rates, adjustments) is still undecided. |
| 34 OLAP Explorer branch | Wider OLAP dimensions | Unmerged branch, not in `main` |
| 48 `fix_profit_bridge_rls_initplan` | RLS fix | The live database has its own versions of these fixes (see below) |
| 55 `drop_old_admin_set_user_role` | Drops the old two-argument role RPC | Not applied |

## On the live database, not in `supabase/migrations`

| Live version | Name | Where the text is |
|---|---|---|
| 20261219150559 to 20261219152950 | RLS initplan fixes (`optimize_can_access_org_initplan`, `inline_can_access_org_and_can_see_org`, `fix_org_and_dim_rls_initplan`, `fix_facts_rls_initplan`, `fix_profit_bridge_v1_no_per_row_rls`) | Applied from the SQL editor; repository has migration 48 instead |
| 20261219230545 | `fix_forecast_sqrt_numeric_cast` | Applied from the SQL editor |
| 20261220020511 | `20261220000052_receive_store_push_rpc` | Copied to `supabase/live_only/20261220000052_receive_store_push_rpc.sql` |

The next step (system review G-07) is to decide each row above, add the missing files, and add a CI check that
compares the live migration list with this folder.

## Data and store changes made outside migrations (22 Dec 2026, at the owner's request)

| Where | Change | Record |
|---|---|---|
| KpopHAVEN store database | Patch 041: refunds sent as returns (75 refunds, 153 lines, PHP 274,300) | `source_side/kpop/041_kpop_returns_from_refunds.sql`, with rollback and test |
| Central `reporting.financial_policy` | KPOP `sends_returns` turned on, note updated | Audit event `kpi.financial_policy_set` |
| Central `reporting.kpi_target` | 48 `net_sales` targets, Dec 2026 to Nov 2027, for KPOP, PSG, ZPU and ALL (same month's average over the prior two years, plus 5%) | 48 audit events `kpi.target_set` |
| KpopHAVEN store database | Patch 042: sales, returns and control totals sent without VAT, VAT separately; meta `tax_basis` inclusive, `tax_rate` 0.12 | `source_side/kpop/042_kpop_sales_without_vat.sql`, with rollback and test |
| Central `reporting.financial_policy` | KPOP `prices_include_vat` turned on | Audit event `kpi.financial_policy_set` |
| Central `reporting.kpi_target` | KPOP `net_sales` targets divided by 1.12 (rounded to PHP 1,000); ALL recomputed | 24 audit events `kpi.target_set` |
| Central database | Migration 64 applied (target screens read `reporting.kpi_target`, faster stock movement policies, one entry per payment method name) | Audit event `migration.screen_check_fixes`; numbered 64 because 63 is taken by the forecasting removal |
| Central database | Migration 62 (masked customer names) applied by the owner in the SQL editor, so it has no `schema_migrations` row | Audit event `migration.masked_customer_names`; file `supabase/migrations/20261222000062_masked_customer_names.sql` |
| ProGear, KpopHAVEN and ZPU store databases | Patch 050: customer codes (KpopHAVEN, ZPU) and masked names on sale lines | `source_side/*/050_*`, each with rollback and test |
| Central `core.dim_customer` | Masked names for ProGear's 80 history customers, masked in ProGear-Staging-v2 | `supabase/one_off/2026-12-22_psg_history_masked_names.sql`; audit event `customer.history_masked_names_added` |
| ProGear, KpopHAVEN and ZPU store databases | Patch 051: city and province on sale lines, never the street | `source_side/*/051_*`, each with rollback and test |
| Warehouse sync | Sales re-sent once for PSG, KPOP and ZPU after patches 050 and 051 | `warehouse-sync` runs with command `replay` |
