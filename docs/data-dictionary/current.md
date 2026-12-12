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

## Row-level security policies

| Table | Policy | Command | Role | Rule |
|---|---|---|---|---|
| app.profiles | profiles_select | SELECT | authenticated | ((id = ( SELECT auth.uid() AS uid)) OR ( SELECT app.is_active() AS is_active)) |
| app.system_settings | settings_select | SELECT | authenticated | ( SELECT app.has_role('super_admin'::text) AS has_role) |
| audit.audit_log | audit_log_select | SELECT | authenticated | ( SELECT app.has_role('super_admin'::text) AS has_role) |
| integration.quarantine_record | quarantine_select | SELECT | authenticated | ( SELECT app.has_role('super_admin'::text) AS has_role) |
| integration.quarantine_record | worker_access | ALL | omnispace_worker | true |
| integration.sync_batch | sync_batch_select | SELECT | authenticated | ( SELECT app.is_active() AS is_active) |
| integration.sync_batch | worker_access | ALL | omnispace_worker | true |
| integration.sync_checkpoint | sync_checkpoint_select | SELECT | authenticated | ( SELECT app.is_active() AS is_active) |
| integration.sync_checkpoint | worker_access | ALL | omnispace_worker | true |
| integration.sync_log | sync_log_select | SELECT | authenticated | ( SELECT app.has_role('super_admin'::text) AS has_role) |
| integration.sync_log | worker_access | ALL | omnispace_worker | true |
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
| api.v_org_connections | view (security_invoker) | |
| api.v_organizations | view (security_invoker) | |
| api.v_quarantine | view (security_invoker) | |
| api.v_source_systems | view (security_invoker) | |
| api.v_sync_batches | view (security_invoker) | |
| api.v_sync_checkpoints | view (security_invoker) | |
| api.v_sync_log | view (security_invoker) | |
| api.admin_review_quarantine | function | (p_quarantine_id bigint, p_action text, p_note text DEFAULT NULL::text) returns boolean |
| api.admin_set_user_active | function | (p_user uuid, p_active boolean) returns void |
| api.admin_set_user_role | function | (p_user uuid, p_role text) returns void |
| api.admin_update_setting | function | (p_key text, p_value jsonb) returns void |
| api.list_users | function | () returns TABLE(id uuid, email text, full_name text, role text, is_active boolean, archived_at timestamp with time zone, created_at timestamp with time zone, last_sign_in_at timestamp with time zone) |
| api.update_my_preferences | function | (p_full_name text DEFAULT NULL::text, p_display_currency text DEFAULT NULL::text, p_theme text DEFAULT NULL::text, p_timezone text DEFAULT NULL::text, p_default_date_range text DEFAULT NULL::text) returns void |
| api.whoami | function | () returns jsonb |

## Worker-only functions (role omnispace_worker; NOLOGIN until D3)

| Function | Signature |
|---|---|
| audit.write_event | (p_action text, p_entity text DEFAULT NULL::text, p_entity_id text DEFAULT NULL::text, p_org_key smallint DEFAULT NULL::smallint, p_result text DEFAULT 'success'::text, p_details jsonb DEFAULT '{}'::jsonb, p_actor_type text DEFAULT NULL::text, p_request_id text DEFAULT NULL::text) returns bigint |
| integration.advance_checkpoint | (p_batch_id uuid) returns text |
| integration.is_contract_entity | (p text) returns boolean |
