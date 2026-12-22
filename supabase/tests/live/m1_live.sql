-- LIVE variant (generated from m1_foundation.sql): no transaction wrapper; ends with a deliberate exception so the SQL tool rolls everything back
-- and returns the summary in the error text. Regenerate with scripts/make_live_tests.py; do not edit by hand.
create temp table t_results (ok boolean, msg text);
-- Milestone 1 acceptance tests. Persist nothing (only rejections and reads), so they are safe on any
-- environment, including the append-only audit log. Any failure raises and exits non-zero under ON_ERROR_STOP.
create or replace function pg_temp.ok(cond boolean, msg text) returns void language plpgsql as $$
begin insert into t_results values (coalesce(cond, false), msg); end $$;

-- Runs stmt as another role and requires a privilege error.
create or replace function pg_temp.denied(stmt text, who text, msg text) returns void language plpgsql as $$
declare got boolean := false;
begin
  begin
    execute format('set local role %I', who);
    execute stmt;
  exception when insufficient_privilege then got := true;
  end;
  reset role;
  insert into t_results values (got, msg);
end $$;

-- Runs stmt and requires an exception whose message contains needle.
create or replace function pg_temp.rejects(stmt text, needle text, msg text) returns void language plpgsql as $$
declare got boolean := false;
begin
  begin execute stmt;
  exception when others then got := position(needle in sqlerrm) > 0;
  end;
  insert into t_results values (got, msg);
end $$;

select pg_temp.ok((select count(*) = 7 from pg_namespace where nspname in ('app','org','integration','core','reporting','audit','api')), 'seven logical schemas exist');
select pg_temp.ok((select count(*) = 0 from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind in ('r','p','v','m')), 'public schema holds no tables or views');
select pg_temp.ok((select count(*) = 0 from pg_class c join pg_namespace n on n.oid=c.relnamespace
                    where c.relkind in ('r','p') and n.nspname in ('app','org','integration','core','reporting','audit') and not c.relrowsecurity), 'every table in owned schemas has RLS enabled');

select pg_temp.denied(format('select 1 from %s limit 1', t), 'anon', format('anon cannot read %s', t))
from (select format('%I.%I', n.nspname, c.relname) as t from pg_class c join pg_namespace n on n.oid=c.relnamespace
      where c.relkind in ('r','p') and n.nspname in ('app','org','audit','integration','core','reporting')) tbl;
create or replace function pg_temp.rows_as_signed_out(t text) returns void language plpgsql as $$
declare n bigint;
begin
  set local role authenticated;
  execute format('select count(*) from %s', t) into n;
  reset role;
  insert into t_results values (n = 0, 'signed-in user with no profile sees 0 rows of ' || t);
end $$;
select pg_temp.rows_as_signed_out(format('%I.%I', n.nspname, c.relname))
from pg_class c join pg_namespace n on n.oid=c.relnamespace
where c.relkind in ('r','p') and n.nspname in ('app','org','audit','integration','core','reporting');
select pg_temp.denied('select audit.write_event(''x'')', 'anon',          'anon cannot call audit.write_event');
select pg_temp.denied('select audit.write_event(''x'')', 'authenticated', 'authenticated cannot call audit.write_event');
select pg_temp.denied('select app.validate_setting(''workspace_name'',''"a"'')', 'authenticated', 'authenticated cannot call app.validate_setting');
select pg_temp.denied('insert into audit.audit_log(action) values (''x'')', 'authenticated', 'authenticated cannot insert into the audit log directly');

select pg_temp.rejects('update audit.audit_log set result = result where false', 'append-only', 'UPDATE is blocked even when no row matches');
select pg_temp.rejects('delete from audit.audit_log where false',                 'append-only', 'DELETE is blocked even when no row matches');
select pg_temp.rejects('truncate audit.audit_log',                                'append-only', 'TRUNCATE is blocked');
select pg_temp.ok((select count(*) >= 1 from audit.audit_log where action = 'migration.seed_reference'), 'seed migration wrote an audit event');
select pg_temp.ok(not has_table_privilege('omnispace_worker','audit.audit_log','INSERT')
              and not has_table_privilege('omnispace_worker','audit.audit_log','UPDATE')
              and not has_table_privilege('omnispace_worker','audit.audit_log','DELETE'), 'worker has no direct write privilege on the audit log');
select pg_temp.ok(has_function_privilege('omnispace_worker','audit.write_event(text,text,text,smallint,text,jsonb,text,text)','EXECUTE'), 'worker can call audit.write_event');

select pg_temp.ok(app.validate_setting('sync_interval_minutes','30'),   'sync_interval_minutes 30 is valid');
select pg_temp.ok(not app.validate_setting('sync_interval_minutes','4'),   'sync_interval_minutes 4 is invalid');
select pg_temp.ok(not app.validate_setting('sync_interval_minutes','1441'), 'sync_interval_minutes 1441 is invalid');
select pg_temp.ok(not app.validate_setting('sync_interval_minutes','60.5'), 'non-integer interval is invalid');
select pg_temp.ok(not app.validate_setting('sync_interval_minutes','"60"'), 'string interval is invalid');
select pg_temp.ok(not app.validate_setting('base_currency','"USD"'),    'base currency must be PHP');
select pg_temp.ok(not app.validate_setting('made_up_key','1'),          'unknown keys are rejected');
select pg_temp.rejects($$insert into app.system_settings(setting_key,setting_value) values ('made_up_key','1')$$, 'system_settings_valid', 'table rejects an unknown key');
select pg_temp.rejects($$insert into app.system_settings(setting_key,setting_value) values ('export_row_limit','0')$$, 'system_settings_valid', 'table rejects an out-of-range value');

select pg_temp.ok((select array_agg(org_code || ':' || registry_status order by org_code) = array['KPOP:approved','PSG:provisional','ZPU:provisional'] from org.organization), 'registry holds KPOP (approved), PSG and ZPU (provisional; ZPU approved by migration 33)');
select pg_temp.ok((select is_active and industry is null and hq_city is null from org.organization where org_code = 'ZPU'), 'ZPU is active with no invented industry or city');
select pg_temp.ok((select count(*) = 0 from org.org_connection c join org.organization o using (org_key) where o.registry_status = 'pending')
              and (select count(*) = 0 from org.org_capability c join org.organization o using (org_key) where o.registry_status = 'pending')
              and (select count(*) = 0 from org.source_system c join org.organization o using (org_key) where o.registry_status = 'pending'), 'no pending organization has a connection, capabilities or source system');
-- The pending guard, on a throwaway pending organization. Each statement ends in an error, so nothing persists.
select pg_temp.rejects($$insert into org.organization (org_code, org_name, is_active, registry_status) values ('TESTPEND', 'Test pending', false, 'pending');
  insert into org.org_connection (org_key) select org_key from org.organization where org_code = 'TESTPEND'; select 1/0$$, 'ORG_PENDING', 'a connection cannot be created for a pending organization');
select pg_temp.rejects($$insert into org.organization (org_code, org_name, is_active, registry_status) values ('TESTPEND', 'Test pending', false, 'pending');
  insert into org.org_capability(org_key,contract_version,timezone,currency_code,order_time_precision,tax_basis,supports) select org_key,'1.3','Asia/Manila','PHP','date','exclusive','{"returns":true,"expenses":true,"targets":true,"inventory_history":true,"channel":true}' from org.organization where org_code = 'TESTPEND'; select 1/0$$, 'ORG_PENDING', 'capabilities cannot be invented for a pending organization');
select pg_temp.rejects($$insert into org.organization (org_code, org_name, is_active, registry_status) values ('TESTPEND', 'Test pending', true, 'pending'); select 1/0$$, 'organization_pending_is_inactive', 'a pending organization cannot be activated');
select pg_temp.ok((select count(*) = 3 and bool_and(not is_enabled) and bool_and(transport = 'undecided') from org.org_connection), 'all three connections (KPOP, PSG, ZPU) exist, disabled, transport undecided');
select pg_temp.rejects($$insert into org.organization(org_code, org_name) values ('bad code','x')$$, 'organization_org_code_check', 'organization code format is enforced');
select pg_temp.rejects($$update org.org_connection set is_enabled = true where org_key = 1$$, 'org_connection_enable_requires_config', 'a connection cannot be enabled before it is configured');
select pg_temp.rejects($$update org.org_connection set schedule_minutes = 4 where org_key = 1$$, 'schedule_minutes_check', 'schedule_minutes below 5 is rejected');
select pg_temp.rejects($$insert into org.org_capability(org_key,contract_version,timezone,currency_code,order_time_precision,tax_basis,supports) values (1,'1.3','Asia/Manila','PHP','date','exclusive','{"returns":true}')$$, 'org_capability_supports_check', 'capability snapshot must declare every supports flag');
select pg_temp.ok((select array_agg(setting_key order by setting_key) = array['base_currency','default_date_range','raw_retention_days','reconciliation_tolerance_php','require_admin_mfa','require_unit_cost','sync_interval_minutes','workspace_name'] from app.system_settings), 'seeded settings: the four documented ones, require_admin_mfa, and the three warehouse settings (M4)');
select pg_temp.ok((select setting_value = '1.00'::jsonb from app.system_settings where setting_key = 'reconciliation_tolerance_php'), 'reconciliation tolerance is PHP 1.00 as System Documentation 22.6 states (D12)');

select pg_temp.ok((select not rolcanlogin and not rolbypassrls and not rolsuper from pg_roles where rolname='omnispace_worker'), 'worker role is NOLOGIN, not BYPASSRLS, not superuser');
select pg_temp.ok((select count(*) = 0 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
                    where n.nspname in ('app','org','audit','api','integration','core','reporting','decision') and p.prokind='f'
                      and not (coalesce(p.proconfig,'{}') @> array['search_path=""'])), 'every function in owned schemas pins search_path');
select pg_temp.ok((select count(*) = 0 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
                    where n.nspname in ('app','org','audit','api','integration','core','reporting','decision') and has_function_privilege('anon',p.oid,'EXECUTE')
                      and p.oid is distinct from to_regprocedure('api.receive_store_push(text,text)')),
                  'anon can execute no function in owned schemas (from migration 35: except api.receive_store_push, the signed store push)');
-- api.olap is approved from Milestone 5 on, the connection RPCs from Milestone 6 on; before their milestone is
-- installed they must not exist at all.
select pg_temp.ok((select array_agg(n.nspname||'.'||p.proname order by (n.nspname||'.'||p.proname) collate "C") = array(select x from unnest(array[
      'api.admin_cancel_batch','api.admin_configure_connection','api.admin_create_adjustment','api.admin_request_sync',
      'api.admin_review_quarantine','api.admin_set_connection_enabled','api.admin_set_user_active','api.admin_set_user_role',
      'api.admin_trigger_backfill','api.admin_update_setting','api.admin_upsert_fx_rate','api.list_users','api.log_export',
      'api.log_report_run','api.olap','api.update_my_preferences','api.whoami',
      'app.has_role','app.is_active',
      -- Migrations 40 to 42 (semantic layer, diagnostics, decision support)
      'api.action_close','api.action_create','api.action_update','api.admin_evaluate_insights','api.admin_map_category',
      'api.admin_set_insight_rule','api.drill_lines_v1','api.insight_acknowledge','api.insight_dismiss','api.kpi_summary_v1',
      'api.notifications_mark_read','api.profit_bridge_v1','app.can_see_org',
      'reporting.drill_dimensions','reporting.filter_sql','reporting.return_dimensions',
      -- Phase 2-6 & in-app forecast RPCs (migrations 43-46, 50)
      'api.admin_create_dq_issue','api.admin_create_risk_item','api.admin_list_account_monitoring',
      'api.admin_update_dq_issue','api.admin_update_risk_item','api.create_collab_thread','api.create_data_request','api.delete_olap_query',
      'api.generate_baseline_forecast','api.post_collab_message','api.rename_olap_query','api.review_reorder_recommendation','api.save_olap_query',
      'api.update_data_request_status','app.can_access_org','app.user_org_key',
      -- Migration 57 (financial calculation layer)
      'api.admin_set_financial_policy','api.admin_set_kpi_target','api.admin_set_kpi_threshold','api.financial_kpis_v1',
      'reporting.kpi_status',
      -- Migration 58 (system review corrections): audit of workflow dispatches; the CSV import of facts is removed
      'api.log_workflow_dispatch',
      -- Migration 59 (data freshness)
      'api.data_freshness_v1',
      -- Migration 60 (Top Customers, privacy by role)
      'api.top_customers_v1']) x
      where (x <> 'api.olap' or to_regclass('reporting.daily_org_channel') is not null)
        and (x not in ('api.admin_configure_connection','api.admin_request_sync','api.admin_set_connection_enabled')
             or to_regprocedure('integration.finish_run(smallint,boolean,text,boolean)') is not null)
        -- Migration 30 (monitoring and egress): approved once installed. The two audit helpers also come with
        -- migration 58, which the live database has without migration 30.
        and (x not in ('api.admin_cancel_batch','api.admin_create_adjustment','api.admin_trigger_backfill',
                       'api.admin_upsert_fx_rate','api.log_export','api.log_report_run')
             or to_regclass('integration.report_run') is not null
             or (x in ('api.log_export','api.log_report_run') and to_regclass('integration.retired_auto_target') is not null))
        and (x <> 'api.log_workflow_dispatch' or to_regclass('integration.retired_auto_target') is not null)
        and (x <> 'api.data_freshness_v1' or to_regprocedure('api.data_freshness_v1()') is not null)
        and (x <> 'api.top_customers_v1' or to_regprocedure('api.top_customers_v1(date,date,text[],integer)') is not null)
        and (x not in ('api.admin_map_category','api.kpi_summary_v1','app.can_see_org') or to_regclass('reporting.metric_definition') is not null)
        and (x not in ('api.drill_lines_v1','api.profit_bridge_v1','reporting.drill_dimensions','reporting.filter_sql',
                       'reporting.return_dimensions') or to_regclass('reporting.v_sales_lines') is not null)
        and (x not in ('api.action_close','api.action_create','api.action_update','api.admin_evaluate_insights',
                       'api.admin_set_insight_rule','api.insight_acknowledge','api.insight_dismiss','api.notifications_mark_read')
             or to_regclass('decision.insight') is not null)
        and (x not in ('api.admin_create_dq_issue','api.admin_list_account_monitoring',
                       'api.admin_update_dq_issue','api.create_collab_thread','api.create_data_request',
                       'api.post_collab_message','api.update_data_request_status','app.can_access_org','app.user_org_key')
             or to_regprocedure('app.user_org_key()') is not null)
        and (x not in ('api.save_olap_query','api.delete_olap_query') or to_regprocedure('api.save_olap_query(text,jsonb,boolean)') is not null)
        and (x <> 'api.review_reorder_recommendation' or to_regprocedure('api.review_reorder_recommendation(bigint,text,text)') is not null)
        and (x <> 'api.generate_baseline_forecast' or to_regprocedure('api.generate_baseline_forecast(text,integer)') is not null)
        and (x <> 'api.admin_update_risk_item' or to_regprocedure('api.admin_update_risk_item(bigint,text,text)') is not null)
        -- Migration 63 removes Forecasting & Risks: its functions are approved only where they still exist.
        and (x <> 'api.admin_create_risk_item' or (to_regprocedure('app.user_org_key()') is not null
             and to_regprocedure('api.admin_create_risk_item(text,text,text,smallint,smallint,text)') is not null))
        and (x <> 'api.rename_olap_query' or to_regprocedure('api.rename_olap_query(bigint,text)') is not null)
        and (x not in ('api.admin_set_financial_policy','api.admin_set_kpi_target','api.admin_set_kpi_threshold',
                       'api.financial_kpis_v1','reporting.kpi_status') or to_regclass('reporting.financial_policy') is not null)
      order by x collate "C")
    from pg_proc p join pg_namespace n on n.oid=p.pronamespace
    where n.nspname in ('app','org','audit','api','integration','core','reporting','decision') and has_function_privilege('authenticated',p.oid,'EXECUTE')),
  'authenticated can execute exactly the approved helper and api functions');
do $$
declare p int; f int; fl text;
begin
  select count(*) filter (where ok), count(*) filter (where not ok), coalesce(string_agg(msg, ' | ') filter (where not ok), 'none') into p, f, fl from t_results;
  raise exception 'LIVE_M1_RESULT passed=% failed=% failures=%', p, f, fl;
end $$;
