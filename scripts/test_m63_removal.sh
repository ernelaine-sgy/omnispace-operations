#!/usr/bin/env bash
# Migration 63 (Forecasting & Risks removed), checked the way the live database will see it:
#   1. install migrations 1-62, then make the database look like the live one: forecast rows present, a changed
#      api.generate_baseline_forecast (live has a fix made in the SQL editor) and an extra read grant for the worker;
#   2. apply migration 63: the audit record must count the rows and hold the live definitions and grants;
#   3. roll back: the function definitions and grants must be the live ones again, the tables empty;
#   4. apply migration 63 again: it must work a second time.
# Local disposable database only (PGHOST/PGPORT/PGUSER). Exit 0 only if everything holds.
set -uo pipefail
cd "$(dirname "$0")/.."
P="psql -v ON_ERROR_STOP=1 -q -X"
Q="psql -X -At"
DB=m63_removal
pg_isready -q || { echo "FAIL  local Postgres is not reachable; nothing was tested"; exit 2; }
fail=0
ok(){ if [ "$1" = "$2" ]; then echo "PASS  $3"; else echo "FAIL  $3 (got '$1', expected '$2')"; fail=1; fi; }
$P -d postgres -c "drop database if exists $DB" -c "create database $DB" >/dev/null
$P -d $DB -f supabase/tests/local_stubs.sql >/dev/null
for f in $(ls supabase/migrations/*.sql | sort); do
  v=$(basename "$f" | cut -c1-14); [ "$v" -le 20261222000062 ] && $P -d $DB -f "$f" >/dev/null
done

$P -d $DB >/dev/null <<'SQL'
-- live-like state
insert into reporting.forecast_run (org_key, model_name) select org_key, 'moving_avg_14' from org.organization where org_code = 'PSG';
insert into reporting.forecast_point (run_id, org_key, forecast_date, predicted_value, lower_bound, upper_bound)
  select r.run_id, r.org_key, d, 10, 5, 15 from reporting.forecast_run r, generate_series(date '2026-12-01', date '2026-12-03', '1 day') d;
insert into governance.risk_item (title, category, likelihood, impact) values ('Test risk', 'operational', 2, 3);
grant select on reporting.forecast_run to omnispace_worker;
do $$ begin
  execute replace(pg_get_functiondef('api.generate_baseline_forecast(text,integer)'::regprocedure),
                  'v_acts numeric[] := ''{}'';', 'v_acts numeric[] := ''{}''; -- live fix');
end $$;
create temp table before_state as
  select md5(pg_get_functiondef('api.generate_baseline_forecast(text,integer)'::regprocedure)) as fdef,
         (select string_agg(p.proacl::text, ',' order by p.oid) from pg_proc p where p.proname in
            ('generate_baseline_forecast','review_reorder_recommendation','admin_create_risk_item','admin_update_risk_item')
            and p.pronamespace = 'api'::regnamespace) as facl,
         (select string_agg(c.oid::regclass::text || coalesce(c.relacl::text, ''), ',' order by c.oid::regclass::text) from pg_class c
           where c.oid in ('reporting.forecast_run'::regclass, 'reporting.forecast_point'::regclass,
                           'reporting.reorder_recommendation'::regclass, 'governance.risk_item'::regclass,
                           'api.v_forecast_runs'::regclass, 'api.v_forecast_points'::regclass,
                           'api.v_reorder_recommendations'::regclass, 'api.v_risk_register'::regclass)) as racl;
create table public.m63_before as select * from before_state;
SQL
ok "$($Q -d $DB -c "select count(*) from reporting.forecast_point")" 3 "live-like state: 3 forecast points before the migration"

$P -d $DB -f supabase/migrations/20261222000063_remove_forecasting_and_risks.sql >/dev/null || { echo "FAIL  migration 63 errored"; fail=1; }
ok "$($Q -d $DB -c "select details #>> '{rows_removed,reporting.forecast_point}' || '/' || (details #>> '{rows_removed,reporting.forecast_run}') || '/' || (details #>> '{rows_removed,governance.risk_item}') from audit.audit_log where action = 'migration.m63_remove_forecasting_and_risks'")" "3/1/1" \
   "the audit record counts the rows removed (3 points, 1 run, 1 risk)"
ok "$($Q -d $DB -c "select count(*) from pg_class where oid::regclass::text in ('reporting.forecast_run','governance.risk_item')")" 0 "the tables are gone"
full=$(psql -X -q -d $DB -f supabase/tests/m63_forecasting_removed.sql 2>&1)
echo "$full" | grep -q "M63 acceptance checks: .* 0 failed" && echo "PASS  migration 63 acceptance checks" || { echo "FAIL  m63 tests: $(echo "$full" | grep -o 'M63 TESTS FAILED.*\|ERROR: .*' | head -1)"; fail=1; }

$P -d $DB -f supabase/rollback/rollback_m63_remove_forecasting_and_risks.sql >/dev/null || { echo "FAIL  rollback errored"; fail=1; }
ok "$($Q -d $DB -c "select md5(pg_get_functiondef('api.generate_baseline_forecast(text,integer)'::regprocedure)) = (select fdef from public.m63_before)")" t \
   "after the rollback api.generate_baseline_forecast is the live version, not the one in migration 50"
ok "$($Q -d $DB -c "select (select string_agg(p.proacl::text, ',' order by p.oid) from pg_proc p where p.proname in ('generate_baseline_forecast','review_reorder_recommendation','admin_create_risk_item','admin_update_risk_item') and p.pronamespace = 'api'::regnamespace) = (select facl from public.m63_before)")" t \
   "after the rollback the four functions have the same grants as before"
ok "$($Q -d $DB -c "select (select string_agg(c.oid::regclass::text || coalesce(c.relacl::text, ''), ',' order by c.oid::regclass::text) from pg_class c where c.oid in ('reporting.forecast_run'::regclass, 'reporting.forecast_point'::regclass, 'reporting.reorder_recommendation'::regclass, 'governance.risk_item'::regclass, 'api.v_forecast_runs'::regclass, 'api.v_forecast_points'::regclass, 'api.v_reorder_recommendations'::regclass, 'api.v_risk_register'::regclass)) = (select racl from public.m63_before)")" t \
   "after the rollback the tables and views have the same grants as before (the worker's extra read grant included)"
ok "$($Q -d $DB -c "select (select count(*) from reporting.forecast_point) + (select count(*) from governance.risk_item)")" 0 \
   "the rollback brings the structure back empty (the removed rows do not come back)"

$P -d $DB -f supabase/migrations/20261222000063_remove_forecasting_and_risks.sql >/dev/null && echo "PASS  migration 63 applies again after the rollback" || { echo "FAIL  second migration 63 errored"; fail=1; }
second=$($P -d $DB -f supabase/migrations/20261222000063_remove_forecasting_and_risks.sql 2>&1)
[ $? -ne 0 ] && echo "PASS  applying migration 63 where it is already applied stops with an error and changes nothing" || { echo "FAIL  migration 63 ran twice in a row"; fail=1; }

$P -d postgres -c "drop database $DB" >/dev/null
[ $fail = 0 ] && echo "M63_REMOVAL_TEST_PASSED" || echo "M63_REMOVAL_TEST_FAILED"
exit $fail
