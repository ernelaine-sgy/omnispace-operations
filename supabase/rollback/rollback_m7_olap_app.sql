-- ROLLBACK for Milestone 7 (migration 30: report catalog, report run history, CSV export audit, stock coverage).
-- Returns the database to its exact post-M6 definition (proved by scripts/test_rollback.sh m7).
-- Effect on data: drops the report run history. Audit entries already written (export.csv, report.run) are KEPT,
-- because the audit log is append-only. Warehouse and reporting data are untouched.
begin;

do $$ begin
  if to_regprocedure('api.log_export(text,int,jsonb,text)') is null then
    raise exception 'M7 is not installed here; nothing to roll back.';
  end if;
end $$;

drop function if exists api.stock_coverage(text, jsonb, int);
drop function if exists api.log_export(text, int, jsonb, text);
drop function if exists api.report_run_finish(uuid, text, int, text);
drop function if exists api.report_run_start(text, text, date, date, text);
drop view if exists reporting.v_stock_coverage;
drop view if exists api.v_report_runs;
drop view if exists api.v_report_catalog;
drop table if exists app.report_run;
drop table if exists app.report_catalog;

select audit.write_event('migration.rollback_m7_olap_app', 'app', null, null, 'success',
  '{"rolled_back":["20261212000030"],"data":"report run history dropped; audit entries kept"}'::jsonb, 'system');
commit;
