-- ROLLBACK for Milestone 4 (migrations 21 to 25: warehouse settings, dimensions, facts, loader, access).
-- Returns the database to its exact pre-M4 definition (proved locally by scripts/test_rollback_m4.sh, which compares a
-- schema fingerprint of "migrations 1-20" with "migrations 1-25 then this script").
--
-- Effect on data: DROPS every warehouse table and its rows (dimensions, facts, control totals, reconciliation, raw
-- records). Warehouse data is derived, so it can be rebuilt by re-running the sync (backfill) after re-applying M4.
-- Not touched: sync batches, sync logs and quarantine records (Milestone 3; append-only by design), and audit rows
-- (append-only; this script ADDS one event recording the rollback).
-- Run as the project owner, as ONE transaction. Safe to run only when migrations 21-25 are present.
begin;

do $$ begin
  if to_regprocedure('integration.load_page(uuid,jsonb)') is null then
    raise exception 'M4 is not installed here; nothing to roll back.';
  end if;
  if to_regprocedure('api.olap(text[],text[],text,date,date,jsonb,integer)') is not null then
    raise exception 'The reporting layer (M5) depends on the warehouse: run rollback_m5_reporting.sql first.';
  end if;
end $$;

-- 25: api view and policies go with their tables; schema usage on core is removed
drop view if exists api.v_reconciliation;
revoke usage on schema core from authenticated, omnispace_worker;

-- 24: loader functions
drop function if exists integration.load_page(uuid, jsonb);
drop function if exists integration.reconcile(smallint, date[]);
drop function if exists integration.purge_raw_records();
drop function if exists integration._apply(text, smallint, uuid, jsonb);
drop function if exists integration._record_key(text, jsonb);
drop function if exists integration._validate(text, jsonb, text, boolean);
drop function if exists integration._mark_changed(smallint, text, int);
drop function if exists integration._payment_method_key(text);
drop function if exists integration._city_key(text, text, text);
drop function if exists integration._customer_key(smallint, text, date);
drop function if exists integration._channel_key(text, text);
drop function if exists integration._product_key(smallint, text, text);
drop function if exists integration._fx(text, date);
drop function if exists integration._date_key(date);
drop function if exists integration._manila_date(timestamptz);
drop function if exists integration._text_or_null(jsonb);
drop function if exists integration._int_ok(jsonb, bigint);
drop function if exists integration._date_ok(jsonb);
drop function if exists integration._ts_ok(jsonb);
drop function if exists integration._id_ok(jsonb);
drop function if exists integration._money_ok(jsonb);

-- 23: facts, control totals, reconciliation, staging
drop table if exists integration.raw_record, integration.changed_date, integration.reconciliation,
  core.source_control_total, core.fact_adjustment, core.fact_targets, core.fact_expenses,
  core.fact_inventory_snapshot, core.fact_returns, core.fact_sales_line;

-- 22: dimensions, lookups, the per-organization member trigger
drop trigger if exists trg_org_members on org.organization;
drop function if exists core.trg_org_members();
drop function if exists core.ensure_org_members(smallint);
drop view if exists core.dim_organization;
drop table if exists core.fx_rate, core.dim_expense_category, core.dim_expense_group, core.dim_payment_method,
  core.dim_payment_type, core.dim_city, core.dim_province, core.dim_region, core.category_map, core.dim_product,
  core.dim_brand, core.dim_subcategory, core.dim_category, core.dim_department, core.dim_customer, core.dim_channel,
  core.dim_order_status, core.dim_date;

-- 21: settings. Restore the allow-list exactly as migration 8 left it, then remove the three warehouse settings.
delete from app.system_settings where setting_key in ('reconciliation_tolerance_php', 'raw_retention_days', 'require_unit_cost');
create or replace function app.validate_setting(p_key text, p_value jsonb) returns boolean
language sql immutable set search_path = '' as $$
  select case p_key
    when 'workspace_name'               then jsonb_typeof(p_value) = 'string' and length(btrim(p_value #>> '{}')) between 1 and 120
    when 'base_currency'                then p_value = '"PHP"'::jsonb
    when 'sync_interval_minutes'        then app._int_between(p_value, 5, 1440)
    when 'reconciliation_tolerance_php' then app._num_between(p_value, 0, 1000000000)
    when 'export_row_limit'             then app._int_between(p_value, 1, 10000000)
    when 'raw_retention_days'           then app._int_between(p_value, 1, 3650)
    when 'default_date_range'           then jsonb_typeof(p_value) = 'string' and (p_value #>> '{}') ~ '^[a-z0-9_]{1,32}$'
    when 'margin_good_pct'              then app._num_between(p_value, 0, 100)
    when 'margin_watch_pct'             then app._num_between(p_value, 0, 100)
    when 'return_rate_good_pct'         then app._num_between(p_value, 0, 100)
    when 'return_rate_watch_pct'        then app._num_between(p_value, 0, 100)
    when 'require_admin_mfa'            then jsonb_typeof(p_value) = 'boolean'
    else false end $$;

-- The migration history table (Supabase keeps it in supabase_migrations) is NOT edited here; on the live project,
-- remove the five version rows with the Supabase CLI ("supabase migration repair --status reverted <version>").

select audit.write_event('migration.rollback_m4_warehouse', 'core', null, null, 'success',
  '{"rolled_back":["20261212000021","20261212000022","20261212000023","20261212000024","20261212000025"],
    "data":"warehouse tables dropped; batches, logs, quarantine and audit kept"}'::jsonb, 'system');
commit;
