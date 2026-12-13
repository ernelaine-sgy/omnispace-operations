-- ROLLBACK for Milestone 5 (migrations 26 to 28: daily summaries, reporting views, OLAP function and access).
-- Returns the database to its exact post-M4 definition (proved by scripts/test_rollback.sh m5). Run this BEFORE
-- rollback_m4_warehouse.sql if both milestones are being removed (reporting depends on the warehouse).
-- Effect on data: drops the four summary tables (derived; rebuilt by reporting.rebuild_all after re-applying M5).
-- Warehouse facts, batches, quarantine and audit rows are untouched. One transaction, run as owner.
begin;

do $$ begin
  if to_regprocedure('api.olap(text[],text[],text,date,date,jsonb,integer)') is null then
    raise exception 'M5 is not installed here; nothing to roll back.';
  end if;
end $$;

-- 28
drop view if exists api.v_inventory_current, api.v_channel_share_monthly_company, api.v_channel_share_monthly,
  api.v_target_vs_actual, api.v_daily_kpis;
drop function if exists api.olap(text[], text[], text, date, date, jsonb, int);
drop view if exists reporting.v_olap_sales;
revoke usage on schema reporting from authenticated;
-- 27
drop view if exists reporting.v_quarantine, reporting.v_inventory_current, reporting.v_channel_share_monthly_company,
  reporting.v_channel_share_monthly, reporting.v_target_vs_actual, reporting.v_daily_kpis, reporting.daily_adjustments;
-- 26
drop function if exists reporting.rebuild_all(smallint);
drop function if exists reporting.refresh_changed();
drop function if exists reporting.rebuild(smallint, text, int[]);
drop table if exists reporting.daily_expenses, reporting.daily_returns, reporting.daily_product_sales, reporting.daily_org_channel;
revoke usage on schema reporting from omnispace_worker;

select audit.write_event('migration.rollback_m5_reporting', 'reporting', null, null, 'success',
  '{"rolled_back":["20261212000026","20261212000027","20261212000028"],"data":"summary tables dropped; warehouse kept"}'::jsonb,
  'system');
commit;
