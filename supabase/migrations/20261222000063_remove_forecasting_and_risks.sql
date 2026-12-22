-- Migration 63: the Forecasting & Risks feature is removed from OmniSpace (owner's decision, 22 Dec 2026).
-- The Organizations page no longer has a Forecasts & Risks tab, and the forecast job is gone. This removes what only
-- that feature used:
--   functions  api.generate_baseline_forecast, api.review_reorder_recommendation,
--              api.admin_create_risk_item, api.admin_update_risk_item
--   views      api.v_forecast_runs, api.v_forecast_points, api.v_reorder_recommendations, api.v_risk_register
--   tables     reporting.forecast_run, reporting.forecast_point, reporting.reorder_recommendation, governance.risk_item
--              (their rows are deleted with them)
-- Kept, because other screens or checks still use them: decision insights (api.v_insights, Action Center),
-- governance.dq_issue with api.v_dq_issues and its two admin functions, governance.control_check and the compliance views.
--
-- Before dropping, the function definitions and the privileges on every removed object are written to the audit log
-- (action migration.m63_remove_forecasting_and_risks), with the number of rows removed. The rollback reads them from
-- there, so it restores exactly what this database had, including changes made outside the migration files.
-- Undo: supabase/rollback/rollback_m63_remove_forecasting_and_risks.sql (structure only; removed rows do not come back).

select audit.write_event('migration.m63_remove_forecasting_and_risks', 'migration', '63', null, 'success',
  jsonb_build_object(
    'functions', (
      select jsonb_agg(jsonb_build_object(
               'signature', p.oid::regprocedure::text,
               'definition', pg_get_functiondef(p.oid),
               'acl', (select jsonb_agg(jsonb_build_object(
                                'grantee', case when a.grantee = 0 then 'PUBLIC' else a.grantee::regrole::text end,
                                'privilege', a.privilege_type) order by a.grantee, a.privilege_type)
                         from aclexplode(p.proacl) a where a.grantee <> p.proowner),
               'acl_is_default', p.proacl is null) order by p.oid::regprocedure::text)
        from pg_proc p
       where p.oid in ('api.generate_baseline_forecast(text,integer)'::regprocedure,
                       'api.review_reorder_recommendation(bigint,text,text)'::regprocedure,
                       'api.admin_create_risk_item(text,text,text,smallint,smallint,text)'::regprocedure,
                       'api.admin_update_risk_item(bigint,text,text)'::regprocedure)),
    'relations', (
      select jsonb_agg(jsonb_build_object(
               'relation', c.oid::regclass::text,
               'acl', (select jsonb_agg(jsonb_build_object(
                                'grantee', case when a.grantee = 0 then 'PUBLIC' else a.grantee::regrole::text end,
                                'privilege', a.privilege_type) order by a.grantee, a.privilege_type)
                         from aclexplode(c.relacl) a where a.grantee <> c.relowner)) order by c.oid::regclass::text)
        from pg_class c
       where c.oid in ('reporting.forecast_run'::regclass, 'reporting.forecast_point'::regclass,
                       'reporting.reorder_recommendation'::regclass, 'governance.risk_item'::regclass,
                       'api.v_forecast_runs'::regclass, 'api.v_forecast_points'::regclass,
                       'api.v_reorder_recommendations'::regclass, 'api.v_risk_register'::regclass)),
    'rows_removed', jsonb_build_object(
      'reporting.forecast_run', (select count(*) from reporting.forecast_run),
      'reporting.forecast_point', (select count(*) from reporting.forecast_point),
      'reporting.reorder_recommendation', (select count(*) from reporting.reorder_recommendation),
      'governance.risk_item', (select count(*) from governance.risk_item))),
  'system');

drop function api.generate_baseline_forecast(text, integer);
drop function api.review_reorder_recommendation(bigint, text, text);
drop function api.admin_create_risk_item(text, text, text, smallint, smallint, text);
drop function api.admin_update_risk_item(bigint, text, text);

drop view api.v_forecast_points;
drop view api.v_forecast_runs;
drop view api.v_reorder_recommendations;
drop view api.v_risk_register;

-- No cascade: if anything else still used these tables, the drop stops here and nothing is removed.
drop table reporting.forecast_point;
drop table reporting.forecast_run;
drop table reporting.reorder_recommendation;
drop table governance.risk_item;
