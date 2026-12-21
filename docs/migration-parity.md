# Migrations: repository and live central database

Checked read-only against the live central project (`icoygxjegprsfnilrolq`, `supabase_migrations.schema_migrations`)
on 22 Dec 2026. Migrations 58, 59 and 60 were applied live on 22 Dec 2026 (versions 20261221222517, 20261221231703 and 20261221235006). A migration is applied live only with the owner's approval.

## In the repository, not on the live database

| Migration | What it is | Note |
|---|---|---|
| 30 `admin_monitoring_and_egress` | Report-run ledger, export audit, backfill, FX and adjustment RPCs | Never applied. Migration 58 brings the export and report-run audit without it. The rest (backfill, cancel batch, FX rates, adjustments) is still undecided. |
| 34 OLAP Explorer branch | Wider OLAP dimensions | Unmerged branch, not in `main` |
| 48 `fix_profit_bridge_rls_initplan` | RLS fix | The live database has its own versions of these fixes (see below) |
| 55 `drop_old_admin_set_user_role` | Drops the old two-argument role RPC | Not applied |
| 61 `top_customers_speed` | Top Customers decides the visible organizations once (migration 60 took about 17 s live, past the 8 s limit) | Waits for the owner's approval |

## On the live database, not in `supabase/migrations`

| Live version | Name | Where the text is |
|---|---|---|
| 20261219150559 to 20261219152950 | RLS initplan fixes (`optimize_can_access_org_initplan`, `inline_can_access_org_and_can_see_org`, `fix_org_and_dim_rls_initplan`, `fix_facts_rls_initplan`, `fix_profit_bridge_v1_no_per_row_rls`) | Applied from the SQL editor; repository has migration 48 instead |
| 20261219230545 | `fix_forecast_sqrt_numeric_cast` | Applied from the SQL editor |
| 20261220020511 | `20261220000052_receive_store_push_rpc` | Copied to `supabase/live_only/20261220000052_receive_store_push_rpc.sql` |

The next step (system review G-07) is to decide each row above, add the missing files, and add a CI check that
compares the live migration list with this folder.
