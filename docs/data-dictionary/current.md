# Data dictionary (generated from the tested clean install; do not edit by hand)

## app.profiles

One row per sign-in account. role and is_active change only through audited Super Admin RPCs.

| Column | Type | Null | Default |
|---|---|---|---|
| id | uuid | NO |  |
| full_name | text | YES |  |
| role | text | NO | 'executive'::text |
| is_active | boolean | NO | false |
| archived_at | timestamp with time zone | YES |  |
| display_currency | character | NO | 'PHP'::bpchar |
| theme | text | NO | 'light'::text |
| timezone | text | NO | 'Asia/Manila'::text |
| default_date_range | text | NO | 'last_30_days'::text |
| created_at | timestamp with time zone | NO | now() |
| updated_at | timestamp with time zone | NO | now() |

## app.system_settings

Super Admin-managed settings. Keys are allow-listed by app.validate_setting().

| Column | Type | Null | Default |
|---|---|---|---|
| setting_key | text | NO |  |
| setting_value | jsonb | NO |  |
| updated_by | uuid | YES |  |
| updated_at | timestamp with time zone | NO | now() |

## audit.audit_log

Append-only. UPDATE, DELETE and TRUNCATE are blocked by privileges AND by triggers.

| Column | Type | Null | Default |
|---|---|---|---|
| id | bigint | NO |  |
| occurred_at | timestamp with time zone | NO | now() |
| actor_id | uuid | YES |  |
| actor_type | text | NO | 'system'::text |
| org_key | smallint | YES |  |
| action | text | NO |  |
| entity | text | YES |  |
| entity_id | text | YES |  |
| result | text | NO | 'success'::text |
| details | jsonb | NO | '{}'::jsonb |
| request_id | text | YES |  |

## core.category_map

| Column | Type | Null | Default |
|---|---|---|---|
| org_key | smallint | NO |  |
| source_category | text | NO |  |
| category_key | integer | NO |  |
| updated_at | timestamp with time zone | NO | now() |

## core.dim_brand

| Column | Type | Null | Default |
|---|---|---|---|
| brand_key | integer | NO |  |
| brand_name | text | NO |  |

## core.dim_category

| Column | Type | Null | Default |
|---|---|---|---|
| category_key | integer | NO |  |
| org_key | smallint | NO |  |
| department_key | smallint | NO |  |
| category_name | text | NO |  |

## core.dim_channel

| Column | Type | Null | Default |
|---|---|---|---|
| channel_key | smallint | NO |  |
| channel_type | text | NO |  |
| platform | text | NO |  |

## core.dim_city

| Column | Type | Null | Default |
|---|---|---|---|
| city_key | integer | NO |  |
| province_key | integer | NO |  |
| city_name | text | NO |  |

## core.dim_customer

Anonymous customers only: source_customer_id is the organization's pseudonymous customer_ref. No names, e-mails or phones ever. One Unknown member per organization (source_customer_id = __UNKNOWN__) for sales without a customer.

| Column | Type | Null | Default |
|---|---|---|---|
| customer_key | bigint | NO |  |
| org_key | smallint | NO |  |
| source_customer_id | text | NO |  |
| segment | text | YES |  |
| first_order_date | date | YES |  |
| is_unknown_member | boolean | NO | false |

## core.dim_date

| Column | Type | Null | Default |
|---|---|---|---|
| date_key | integer | NO |  |
| full_date | date | NO |  |
| year | smallint | NO |  |
| quarter | smallint | NO |  |
| month | smallint | NO |  |
| month_name | text | NO |  |
| year_quarter | text | NO |  |
| year_month | text | NO |  |
| iso_week | smallint | NO |  |
| day | smallint | NO |  |
| day_of_week | smallint | NO |  |
| day_name | text | NO |  |
| is_weekend | boolean | NO |  |

## core.dim_department

| Column | Type | Null | Default |
|---|---|---|---|
| department_key | smallint | NO |  |
| department_name | text | NO |  |

## core.dim_expense_category

| Column | Type | Null | Default |
|---|---|---|---|
| expense_category_key | smallint | NO |  |
| expense_group_key | smallint | NO |  |
| category_name | text | NO |  |

## core.dim_expense_group

| Column | Type | Null | Default |
|---|---|---|---|
| expense_group_key | smallint | NO |  |
| group_name | text | NO |  |

## core.dim_order_status

| Column | Type | Null | Default |
|---|---|---|---|
| status_key | smallint | NO |  |
| status_name | text | NO |  |

## core.dim_payment_method

| Column | Type | Null | Default |
|---|---|---|---|
| payment_method_key | smallint | NO |  |
| payment_type_key | smallint | NO |  |
| method_name | text | NO |  |

## core.dim_payment_type

| Column | Type | Null | Default |
|---|---|---|---|
| payment_type_key | smallint | NO |  |
| type_name | text | NO |  |

## core.dim_product

| Column | Type | Null | Default |
|---|---|---|---|
| product_key | bigint | NO |  |
| org_key | smallint | NO |  |
| source_product_id | text | NO |  |
| sku | text | YES |  |
| product_name | text | NO |  |
| subcategory_key | integer | NO |  |
| brand_key | integer | NO |  |
| source_category | text | YES |  |
| source_subcategory | text | YES |  |
| list_price | numeric | YES |  |
| unit_cost | numeric | YES |  |
| cost_basis | text | YES |  |
| is_active | boolean | NO | true |
| is_placeholder | boolean | NO | false |
| source_updated_at | timestamp with time zone | YES |  |
| updated_at | timestamp with time zone | NO | now() |

## core.dim_province

| Column | Type | Null | Default |
|---|---|---|---|
| province_key | integer | NO |  |
| region_key | smallint | NO |  |
| province_name | text | NO |  |

## core.dim_region

| Column | Type | Null | Default |
|---|---|---|---|
| region_key | smallint | NO |  |
| region_name | text | NO |  |

## core.dim_subcategory

| Column | Type | Null | Default |
|---|---|---|---|
| subcategory_key | integer | NO |  |
| category_key | integer | NO |  |
| subcategory_name | text | NO |  |

## core.fact_adjustment

| Column | Type | Null | Default |
|---|---|---|---|
| adjustment_id | bigint | NO |  |
| org_key | smallint | NO |  |
| date_key | integer | NO |  |
| measure | text | NO |  |
| amount_php | numeric | NO |  |
| reason | text | NO |  |
| created_by | uuid | NO |  |
| created_at | timestamp with time zone | NO | now() |

## core.fact_expenses

| Column | Type | Null | Default |
|---|---|---|---|
| expense_key | bigint | NO |  |
| org_key | smallint | NO |  |
| source_expense_id | text | NO |  |
| date_key | integer | NO |  |
| expense_category_key | smallint | NO |  |
| source_category | text | NO |  |
| description | text | YES |  |
| amount | numeric | NO |  |
| tax_amount | numeric | NO |  |
| currency_code | character | NO |  |
| fx_rate_to_php | numeric | NO |  |
| amount_php | numeric | YES |  |
| tax_php | numeric | YES |  |
| source_updated_at | timestamp with time zone | NO |  |
| batch_id | uuid | NO |  |
| loaded_at | timestamp with time zone | NO | now() |

## core.fact_inventory_snapshot

| Column | Type | Null | Default |
|---|---|---|---|
| org_key | smallint | NO |  |
| date_key | integer | NO |  |
| product_key | bigint | NO |  |
| quantity_on_hand | integer | NO |  |
| quantity_reserved | integer | YES |  |
| reorder_level | integer | YES |  |
| unit_cost | numeric | YES |  |
| cost_basis | text | NO |  |
| currency_code | character | NO |  |
| fx_rate_to_php | numeric | NO |  |
| inventory_value | numeric | YES |  |
| inventory_value_php | numeric | YES |  |
| source_updated_at | timestamp with time zone | NO |  |
| batch_id | uuid | NO |  |
| loaded_at | timestamp with time zone | NO | now() |

## core.fact_returns

| Column | Type | Null | Default |
|---|---|---|---|
| return_key | bigint | NO |  |
| org_key | smallint | NO |  |
| source_return_id | text | NO |  |
| source_return_line_id | text | NO |  |
| source_order_id | text | NO |  |
| source_order_line_id | text | NO |  |
| returned_at | timestamp with time zone | NO |  |
| date_key | integer | NO |  |
| product_key | bigint | NO |  |
| channel_key | smallint | NO |  |
| return_quantity | integer | NO |  |
| refund_amount | numeric | NO |  |
| tax_refunded | numeric | NO |  |
| reason | text | YES |  |
| restocked | boolean | YES |  |
| currency_code | character | NO |  |
| fx_rate_to_php | numeric | NO |  |
| refund_php | numeric | YES |  |
| tax_refunded_php | numeric | YES |  |
| source_updated_at | timestamp with time zone | NO |  |
| batch_id | uuid | NO |  |
| loaded_at | timestamp with time zone | NO | now() |

## core.fact_sales_line

| Column | Type | Null | Default |
|---|---|---|---|
| sales_line_key | bigint | NO |  |
| org_key | smallint | NO |  |
| source_order_id | text | NO |  |
| source_order_line_id | text | NO |  |
| line_no | integer | NO |  |
| order_ts | timestamp with time zone | NO |  |
| date_key | integer | NO |  |
| product_key | bigint | NO |  |
| channel_key | smallint | NO |  |
| customer_key | bigint | NO |  |
| city_key | integer | NO |  |
| payment_method_key | smallint | NO |  |
| status_key | smallint | NO |  |
| source_status | text | YES |  |
| quantity | integer | NO |  |
| unit_price | numeric | NO |  |
| discount_amount | numeric | NO |  |
| tax_amount | numeric | NO |  |
| shipping_fee | numeric | NO |  |
| unit_cost | numeric | YES |  |
| cost_basis | text | NO |  |
| discount_basis | text | NO |  |
| product_identity | text | NO | 'known'::text |
| currency_code | character | NO |  |
| fx_rate_to_php | numeric | NO |  |
| gross_amount | numeric | YES |  |
| net_sales | numeric | YES |  |
| total_amount | numeric | YES |  |
| cogs | numeric | YES |  |
| gross_profit | numeric | YES |  |
| gross_php | numeric | YES |  |
| discount_php | numeric | YES |  |
| net_sales_php | numeric | YES |  |
| tax_php | numeric | YES |  |
| shipping_php | numeric | YES |  |
| total_php | numeric | YES |  |
| cogs_php | numeric | YES |  |
| gross_profit_php | numeric | YES |  |
| source_updated_at | timestamp with time zone | NO |  |
| batch_id | uuid | NO |  |
| loaded_at | timestamp with time zone | NO | now() |

## core.fact_targets

| Column | Type | Null | Default |
|---|---|---|---|
| org_key | smallint | NO |  |
| target_month_key | integer | NO |  |
| metric | text | NO |  |
| source_target_id | text | NO |  |
| target_amount | numeric | NO |  |
| currency_code | character | NO |  |
| fx_rate_to_php | numeric | NO |  |
| target_amount_php | numeric | YES |  |
| source_updated_at | timestamp with time zone | NO |  |
| batch_id | uuid | NO |  |
| loaded_at | timestamp with time zone | NO | now() |

## core.fx_rate

| Column | Type | Null | Default |
|---|---|---|---|
| rate_date | date | NO |  |
| currency_code | character | NO |  |
| php_per_unit | numeric | NO |  |
| source | text | NO |  |
| updated_at | timestamp with time zone | NO | now() |

## core.source_control_total

| Column | Type | Null | Default |
|---|---|---|---|
| org_key | smallint | NO |  |
| control_date | date | NO |  |
| order_lines | integer | NO |  |
| net_sales | numeric | NO |  |
| source_updated_at | timestamp with time zone | NO |  |
| batch_id | uuid | NO |  |
| loaded_at | timestamp with time zone | NO | now() |

## integration.changed_date

| Column | Type | Null | Default |
|---|---|---|---|
| org_key | smallint | NO |  |
| fact | text | NO |  |
| date_key | integer | NO |  |
| marked_at | timestamp with time zone | NO | now() |

## integration.quarantine_record

| Column | Type | Null | Default |
|---|---|---|---|
| quarantine_id | bigint | NO |  |
| batch_id | uuid | NO |  |
| org_key | smallint | NO |  |
| entity | text | NO |  |
| source_record_key | text | YES |  |
| payload | jsonb | NO |  |
| reasons | jsonb | NO |  |
| status | text | NO | 'open'::text |
| received_at | timestamp with time zone | NO | now() |
| reviewed_by | uuid | YES |  |
| reviewed_at | timestamp with time zone | YES |  |
| review_note | text | YES |  |
| replayed_in_batch | uuid | YES |  |

## integration.raw_record

Staging (System Documentation 20.6): every record exactly as received, with its outcome. loaded = fact or dimension written; unchanged = an older or identical version (correction rule); deleted = tombstone applied; rejected = also in quarantine. Kept raw_retention_days (30), then purged by integration.purge_raw_records(). Super Admin only.

| Column | Type | Null | Default |
|---|---|---|---|
| raw_id | bigint | NO |  |
| batch_id | uuid | NO |  |
| org_key | smallint | NO |  |
| entity | text | NO |  |
| source_id | text | YES |  |
| source_updated_at | timestamp with time zone | YES |  |
| payload | jsonb | NO |  |
| status | text | NO |  |
| reject_reasons | jsonb | YES |  |
| received_at | timestamp with time zone | NO | now() |

## integration.reconciliation

| Column | Type | Null | Default |
|---|---|---|---|
| org_key | smallint | NO |  |
| control_date | date | NO |  |
| control_lines | integer | YES |  |
| control_net_sales | numeric | YES |  |
| loaded_lines | integer | NO |  |
| loaded_net_sales | numeric | NO |  |
| diff_net_sales | numeric | YES |  |
| tolerance_php | numeric | NO |  |
| status | text | NO |  |
| checked_at | timestamp with time zone | NO | now() |

## integration.sync_batch

One run of one contract entity for one source system. Status moves queued -> running -> succeeded|partial|failed, or queued|running -> cancelled; terminal rows are immutable (trigger). At most one queued/running batch per source+entity.

| Column | Type | Null | Default |
|---|---|---|---|
| batch_id | uuid | NO | gen_random_uuid() |
| org_key | smallint | NO |  |
| source_system_key | smallint | NO |  |
| entity | text | NO |  |
| run_type | text | NO |  |
| status | text | NO | 'queued'::text |
| idempotency_key | text | YES |  |
| retry_of | uuid | YES |  |
| requested_by | uuid | YES |  |
| updated_since | timestamp with time zone | NO |  |
| after_key | text | YES |  |
| updated_until | timestamp with time zone | NO |  |
| cursor_end_updated_at | timestamp with time zone | YES |  |
| cursor_end_key | text | YES |  |
| records_received | integer | NO | 0 |
| records_accepted | integer | NO | 0 |
| records_rejected | integer | NO | 0 |
| records_processed | integer | NO | 0 |
| failure_code | text | YES |  |
| queued_at | timestamp with time zone | NO | now() |
| started_at | timestamp with time zone | YES |  |
| finished_at | timestamp with time zone | YES |  |

## integration.sync_checkpoint

| Column | Type | Null | Default |
|---|---|---|---|
| source_system_key | smallint | NO |  |
| entity | text | NO |  |
| org_key | smallint | NO |  |
| cursor_updated_at | timestamp with time zone | NO |  |
| cursor_key | text | NO |  |
| last_batch_id | uuid | NO |  |
| last_success_at | timestamp with time zone | NO |  |
| updated_at | timestamp with time zone | NO | now() |

## integration.sync_log

| Column | Type | Null | Default |
|---|---|---|---|
| log_id | bigint | NO |  |
| batch_id | uuid | YES |  |
| org_key | smallint | NO |  |
| logged_at | timestamp with time zone | NO | now() |
| level | text | NO |  |
| event | text | NO |  |
| message | text | YES |  |
| details | jsonb | NO | '{}'::jsonb |

## integration.sync_watermark

| Column | Type | Null | Default |
|---|---|---|---|
| source_system_key | smallint | NO |  |
| entity | text | NO |  |
| scanned_until | timestamp with time zone | NO |  |
| last_batch_id | uuid | NO |  |
| updated_at | timestamp with time zone | NO | now() |

## org.connection_check

| Column | Type | Null | Default |
|---|---|---|---|
| id | bigint | NO |  |
| org_key | smallint | NO |  |
| checked_at | timestamp with time zone | NO | now() |
| result | text | NO |  |
| detail | text | YES |  |
| latency_ms | integer | YES |  |

## org.org_capability

| Column | Type | Null | Default |
|---|---|---|---|
| org_key | smallint | NO |  |
| captured_at | timestamp with time zone | NO | now() |
| contract_version | text | NO |  |
| timezone | text | NO |  |
| currency_code | character | NO |  |
| order_time_precision | text | NO |  |
| tax_basis | text | NO |  |
| supports | jsonb | NO |  |

## org.org_connection

| Column | Type | Null | Default |
|---|---|---|---|
| org_key | smallint | NO |  |
| transport | text | NO | 'undecided'::text |
| endpoint | text | YES |  |
| vault_secret_id | uuid | YES |  |
| schedule_minutes | integer | NO | 60 |
| overlap_seconds | integer | NO | 600 |
| is_enabled | boolean | NO | false |
| status | text | NO | 'never_synced'::text |
| last_success_at | timestamp with time zone | YES |  |
| last_check_at | timestamp with time zone | YES |  |
| last_check_result | text | YES |  |
| created_at | timestamp with time zone | NO | now() |
| updated_at | timestamp with time zone | NO | now() |
| publishable_key | text | YES |  |
| sync_email | text | YES |  |
| sync_requested_at | timestamp with time zone | YES |  |
| last_error_code | text | YES |  |

## org.organization

| Column | Type | Null | Default |
|---|---|---|---|
| org_key | smallint | NO |  |
| org_code | text | NO |  |
| org_name | text | NO |  |
| industry | text | YES |  |
| hq_city | text | YES |  |
| is_active | boolean | NO | true |
| created_at | timestamp with time zone | NO | now() |
| updated_at | timestamp with time zone | NO | now() |
| registry_status | text | NO | 'approved'::text |
| registry_note | text | YES |  |

## org.source_system

| Column | Type | Null | Default |
|---|---|---|---|
| source_system_key | smallint | NO |  |
| org_key | smallint | NO |  |
| system_code | text | NO |  |
| system_name | text | NO |  |
| adapter_ref | text | YES |  |
| contract_version | text | YES |  |
| approval_status | text | NO |  |
| is_active | boolean | NO | false |
| notes | text | YES |  |
| created_at | timestamp with time zone | NO | now() |
| updated_at | timestamp with time zone | NO | now() |

## reporting.daily_expenses

| Column | Type | Null | Default |
|---|---|---|---|
| date_key | integer | NO |  |
| org_key | smallint | NO |  |
| expense_category_key | smallint | NO |  |
| entries | integer | NO |  |
| amount_php | numeric | NO |  |
| tax_php | numeric | NO |  |
| refreshed_at | timestamp with time zone | NO | now() |

## reporting.daily_org_channel

| Column | Type | Null | Default |
|---|---|---|---|
| date_key | integer | NO |  |
| org_key | smallint | NO |  |
| channel_key | smallint | NO |  |
| orders | integer | NO |  |
| lines | integer | NO |  |
| units | integer | NO |  |
| gross_php | numeric | NO |  |
| discount_php | numeric | NO |  |
| net_sales_php | numeric | NO |  |
| tax_php | numeric | NO |  |
| shipping_php | numeric | NO |  |
| total_php | numeric | NO |  |
| costed_lines | integer | NO |  |
| net_sales_costed_php | numeric | NO |  |
| cogs_php | numeric | YES |  |
| gross_profit_php | numeric | YES |  |
| refreshed_at | timestamp with time zone | NO | now() |

## reporting.daily_product_sales

| Column | Type | Null | Default |
|---|---|---|---|
| date_key | integer | NO |  |
| org_key | smallint | NO |  |
| product_key | bigint | NO |  |
| channel_key | smallint | NO |  |
| orders | integer | NO |  |
| units | integer | NO |  |
| discount_php | numeric | NO |  |
| net_sales_php | numeric | NO |  |
| tax_php | numeric | NO |  |
| costed_lines | integer | NO |  |
| net_sales_costed_php | numeric | NO |  |
| cogs_php | numeric | YES |  |
| gross_profit_php | numeric | YES |  |
| refreshed_at | timestamp with time zone | NO | now() |

## reporting.daily_returns

| Column | Type | Null | Default |
|---|---|---|---|
| date_key | integer | NO |  |
| org_key | smallint | NO |  |
| return_lines | integer | NO |  |
| units | integer | NO |  |
| refund_php | numeric | NO |  |
| tax_refunded_php | numeric | NO |  |
| refreshed_at | timestamp with time zone | NO | now() |

## Row-level security policies

| Table | Policy | Command | Role | Rule |
|---|---|---|---|---|
| app.profiles | profiles_select | SELECT | authenticated | ((id = ( SELECT auth.uid() AS uid)) OR ( SELECT app.is_active() AS is_active)) |
| app.system_settings | settings_select | SELECT | authenticated | ( SELECT app.has_role('super_admin'::text) AS has_role) |
| audit.audit_log | audit_log_select | SELECT | authenticated | ( SELECT app.has_role('super_admin'::text) AS has_role) |
| integration.changed_date | changed_date_select | SELECT | authenticated | ( SELECT app.has_role('super_admin'::text) AS has_role) |
| integration.quarantine_record | quarantine_select | SELECT | authenticated | ( SELECT app.has_role('super_admin'::text) AS has_role) |
| integration.quarantine_record | worker_access | ALL | omnispace_worker | true |
| integration.raw_record | raw_record_select | SELECT | authenticated | ( SELECT app.has_role('super_admin'::text) AS has_role) |
| integration.reconciliation | active_read | SELECT | authenticated | ( SELECT app.is_active() AS is_active) |
| integration.sync_batch | sync_batch_select | SELECT | authenticated | ( SELECT app.is_active() AS is_active) |
| integration.sync_batch | worker_access | ALL | omnispace_worker | true |
| integration.sync_checkpoint | sync_checkpoint_select | SELECT | authenticated | ( SELECT app.is_active() AS is_active) |
| integration.sync_checkpoint | worker_access | ALL | omnispace_worker | true |
| integration.sync_log | sync_log_select | SELECT | authenticated | ( SELECT app.has_role('super_admin'::text) AS has_role) |
| integration.sync_log | worker_access | ALL | omnispace_worker | true |
| integration.sync_watermark | sync_watermark_select | SELECT | authenticated | ( SELECT app.is_active() AS is_active) |
| org.connection_check | connection_check_select | SELECT | authenticated | ( SELECT app.is_active() AS is_active) |
| org.connection_check | worker_access | ALL | omnispace_worker | true |
| org.org_capability | org_capability_select | SELECT | authenticated | ( SELECT app.is_active() AS is_active) |
| org.org_capability | worker_access | ALL | omnispace_worker | true |
| org.org_connection | org_connection_select | SELECT | authenticated | ( SELECT app.is_active() AS is_active) |
| org.org_connection | worker_access | ALL | omnispace_worker | true |
| org.organization | organization_select | SELECT | authenticated | ( SELECT app.is_active() AS is_active) |
| org.organization | worker_access | ALL | omnispace_worker | true |
| org.source_system | source_system_select | SELECT | authenticated | ( SELECT app.is_active() AS is_active) |
| org.source_system | worker_access | ALL | omnispace_worker | true |

## API surface (schema api, the only schema meant for the Data API)

| Object | Kind | Signature |
|---|---|---|
| api.v_audit_log | view (security_invoker) | |
| api.v_channel_share_monthly | view (security_invoker) | |
| api.v_channel_share_monthly_company | view (security_invoker) | |
| api.v_daily_kpis | view (security_invoker) | |
| api.v_inventory_current | view (security_invoker) | |
| api.v_org_connections | view (security_invoker) | |
| api.v_organizations | view (security_invoker) | |
| api.v_quarantine | view (security_invoker) | |
| api.v_reconciliation | view (security_invoker) | |
| api.v_source_systems | view (security_invoker) | |
| api.v_sync_batches | view (security_invoker) | |
| api.v_sync_checkpoints | view (security_invoker) | |
| api.v_sync_log | view (security_invoker) | |
| api.v_target_vs_actual | view (security_invoker) | |
| api.admin_configure_connection | function | (p_org_code text, p_endpoint text, p_publishable_key text, p_sync_email text, p_sync_password text) returns void |
| api.admin_request_sync | function | (p_org_code text) returns void |
| api.admin_review_quarantine | function | (p_quarantine_id bigint, p_action text, p_note text DEFAULT NULL::text) returns boolean |
| api.admin_set_connection_enabled | function | (p_org_code text, p_enabled boolean) returns void |
| api.admin_set_user_active | function | (p_user uuid, p_active boolean) returns void |
| api.admin_set_user_role | function | (p_user uuid, p_role text) returns void |
| api.admin_update_setting | function | (p_key text, p_value jsonb) returns void |
| api.list_users | function | () returns TABLE(id uuid, email text, full_name text, role text, is_active boolean, archived_at timestamp with time zone, created_at timestamp with time zone, last_sign_in_at timestamp with time zone) |
| api.olap | function | (p_dimensions text[], p_measures text[], p_mode text, p_date_from date, p_date_to date, p_filters jsonb DEFAULT '{}'::jsonb, p_limit integer DEFAULT 1000) returns jsonb |
| api.update_my_preferences | function | (p_full_name text DEFAULT NULL::text, p_display_currency text DEFAULT NULL::text, p_theme text DEFAULT NULL::text, p_timezone text DEFAULT NULL::text, p_default_date_range text DEFAULT NULL::text) returns void |
| api.whoami | function | () returns jsonb |

## Worker-only functions (role omnispace_worker; NOLOGIN until D3)

| Function | Signature |
|---|---|
| audit.write_event | (p_action text, p_entity text DEFAULT NULL::text, p_entity_id text DEFAULT NULL::text, p_org_key smallint DEFAULT NULL::smallint, p_result text DEFAULT 'success'::text, p_details jsonb DEFAULT '{}'::jsonb, p_actor_type text DEFAULT NULL::text, p_request_id text DEFAULT NULL::text) returns bigint |
| integration.advance_checkpoint | (p_batch_id uuid) returns text |
| integration.connection_credentials | (p_org_key smallint) returns jsonb |
| integration.due_connections | (p_now timestamp with time zone) returns TABLE(org_key smallint, org_code text, source_system_key smallint) |
| integration.finish_batch | (p_batch_id uuid, p_failure_code text DEFAULT NULL::text, p_window_complete boolean DEFAULT true) returns jsonb |
| integration.finish_run | (p_org_key smallint, p_ok boolean, p_error_code text DEFAULT NULL::text, p_more_pending boolean DEFAULT false) returns void |
| integration.is_contract_entity | (p text) returns boolean |
| integration.load_page | (p_batch_id uuid, p_page jsonb) returns jsonb |
| integration.mark_stale | (p_now timestamp with time zone) returns integer |
| integration.next_window | (p_source_system_key smallint, p_entity text) returns jsonb |
| integration.open_batch | (p_org_key smallint, p_source_system_key smallint, p_entity text, p_run_type text, p_since timestamp with time zone, p_after_key text, p_until timestamp with time zone) returns uuid |
| integration.purge_raw_records | () returns integer |
| integration.reconcile | (p_org smallint, p_dates date[]) returns integer |
| integration.record_capability | (p_org_key smallint, p_meta jsonb) returns jsonb |
| integration.record_cursor | (p_batch_id uuid, p_updated_at timestamp with time zone, p_key text) returns void |
