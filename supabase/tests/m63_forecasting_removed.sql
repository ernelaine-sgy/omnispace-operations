-- Migration 63 acceptance tests: Forecasting & Risks is gone, and what other screens use is still there.
-- One transaction, ALWAYS rolled back.
begin;

create temp table t_results (ok boolean, msg text);
create function pg_temp.chk(cond boolean, msg text) returns void language plpgsql as $$
begin insert into t_results values (coalesce(cond, false), msg); end $$;

select pg_temp.chk(to_regprocedure('api.generate_baseline_forecast(text,integer)') is null
               and to_regprocedure('api.review_reorder_recommendation(bigint,text,text)') is null,
                   'the forecast and reorder functions are gone');
select pg_temp.chk(to_regprocedure('api.admin_create_risk_item(text,text,text,smallint,smallint,text)') is null
               and to_regprocedure('api.admin_update_risk_item(bigint,text,text)') is null,
                   'the risk register functions are gone');
select pg_temp.chk(to_regclass('api.v_forecast_runs') is null and to_regclass('api.v_forecast_points') is null
               and to_regclass('api.v_reorder_recommendations') is null and to_regclass('api.v_risk_register') is null,
                   'the four API views are gone');
select pg_temp.chk(to_regclass('reporting.forecast_run') is null and to_regclass('reporting.forecast_point') is null
               and to_regclass('reporting.reorder_recommendation') is null and to_regclass('governance.risk_item') is null,
                   'the four tables are gone');
select pg_temp.chk(not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                                where n.nspname in ('api','app','reporting','governance','integration','core','decision')
                                  and (p.prosrc ilike '%forecast_run%' or p.prosrc ilike '%forecast_point%'
                                       or p.prosrc ilike '%reorder_recommendation%' or p.prosrc ilike '%risk_item%')),
                   'no remaining function refers to the removed tables');

-- Kept: decision insights (Action Center), data quality issues, compliance controls.
select pg_temp.chk(to_regclass('api.v_insights') is not null, 'decision insights (Action Center) are kept');
select pg_temp.chk(to_regclass('governance.dq_issue') is not null and to_regclass('api.v_dq_issues') is not null
               and to_regprocedure('api.admin_create_dq_issue(text,text,text,text,text,integer,date)') is not null
               and to_regprocedure('api.admin_update_dq_issue(bigint,text,uuid,text)') is not null,
                   'data quality issues are kept');
select pg_temp.chk(to_regclass('governance.control_check') is not null and to_regclass('api.v_control_checks') is not null
               and to_regclass('api.v_compliance_summary') is not null
               and (select count(*) from governance.control_check) >= 4, 'compliance controls are kept with their rows');

-- The audit record the rollback needs.
select pg_temp.chk((select jsonb_array_length(details -> 'functions') = 4 and jsonb_array_length(details -> 'relations') = 8
                           and details -> 'rows_removed' ? 'reporting.forecast_point'
                           and actor_type = 'system' and actor_id is null
                      from audit.audit_log where action = 'migration.m63_remove_forecasting_and_risks' order by id desc limit 1),
                   'the removal is in the audit log with 4 function definitions, 8 privilege lists and the rows removed');
select pg_temp.chk((select bool_and(f ->> 'definition' like 'CREATE OR REPLACE FUNCTION api.%' and f -> 'acl' is not null)
                      from audit.audit_log a, jsonb_array_elements(a.details -> 'functions') f
                     where a.id = (select max(id) from audit.audit_log where action = 'migration.m63_remove_forecasting_and_risks')),
                   'each recorded function has its full definition and its grants');
select pg_temp.chk((select bool_and(r -> 'acl' @> '[{"grantee": "authenticated", "privilege": "SELECT"}]')
                      from audit.audit_log a, jsonb_array_elements(a.details -> 'relations') r
                     where a.id = (select max(id) from audit.audit_log where action = 'migration.m63_remove_forecasting_and_risks')),
                   'each recorded table and view keeps its read grant for signed-in users');

do $$
declare p int; f int; fl text;
begin
  select count(*) filter (where ok), count(*) filter (where not ok), coalesce(string_agg(msg, ' | ') filter (where not ok), 'none') into p, f, fl from t_results;
  if f > 0 then raise exception 'M63 TESTS FAILED: % passed, % failed: %', p, f, fl; end if;
  raise notice 'PASS  M63 acceptance checks: % passed, 0 failed', p;
end $$;
rollback;
