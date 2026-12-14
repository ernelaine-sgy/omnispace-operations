#!/usr/bin/env bash
# Each deliberate break of migration 34 (report history, export audit, stock coverage) must make
# supabase/tests/m34_olap_app.sql FAIL (failed checks or an error). Uses the disposable test database only
# (run scripts/run_local_tests.sh first).
cd "$(dirname "$0")/.."
D="psql -d omnispace_central_test -v ON_ERROR_STOP=1 -qAt"
caught=0; total=0
check(){ out=$($D -f supabase/tests/m34_olap_app.sql 2>&1); rc=$?; total=$((total+1))
  if [ $rc -ne 0 ] || echo "$out" | grep -q "M34 TESTS FAILED"; then caught=$((caught+1)); echo "CAUGHT: $1  ->  $(echo "$out" | grep -o 'failed: .*\|ERROR: .*' | head -1 | cut -c1-140)"; else echo "MISSED: $1"; fi; }
mut(){ $D -c "$2" >/dev/null 2>&1 || echo "  (mutation SQL failed for: $1)"; check "$1"; $D -c "$3" >/dev/null 2>&1 || echo "  (restore failed for: $1)"; }
fmut(){ fn="$2"; orig=$($D -c "select pg_get_functiondef('$fn'::regprocedure)"); mod="${orig//"$3"/"$4"}"
  [ "$orig" = "$mod" ] && echo "  (substring not found for: $1)"
  echo "$mod" | $D -f - >/dev/null 2>&1 || echo "  (mutated function did not compile: $1)"; check "$1"; echo "$orig" | $D -f - >/dev/null 2>&1; }
vmut(){ v="$2"; orig=$($D -c "select pg_get_viewdef('$v'::regclass)"); mod="${orig//"$3"/"$4"}"
  [ "$orig" = "$mod" ] && echo "  (substring not found for: $1)"
  $D -c "create or replace view $v with (security_invoker = true) as $mod" >/dev/null 2>&1 || echo "  (mutated view did not compile: $1)"
  check "$1"; $D -c "create or replace view $v with (security_invoker = true) as $orig" >/dev/null 2>&1 || echo "  (restore failed: $1)"; }

S="api.report_run_start(text,text,date,date,text)"
F="api.report_run_finish(uuid,text,integer,text)"
L="api.log_export(text,integer,jsonb,text)"
C="api.stock_coverage(text,jsonb,integer)"
fmut "a run is saved without who ran it"                   "$S" "values (p_report_code, (select auth.uid()), v_org" "values (p_report_code, null, v_org"
fmut "inactive users may start runs"                       "$S" "if not app.is_active() then raise exception 'NOT_ACTIVE'" "if false then raise exception 'NOT_ACTIVE'"
fmut "anyone may finish anyone's run"                      "$F" "or r.run_by is distinct from (select auth.uid())" ""
fmut "a finished run can be changed again"                 "$F" "if r.status <> 'running' then" "if false then"
fmut "a failed run writes no audit entry"                  "$F" "if p_status = 'failed' then
    perform" "if false then
    perform"
fmut "export audit records no actor-facing row count"      "$L" "jsonb_build_object('screen', p_screen, 'row_count', p_row_count)" "jsonb_build_object('screen', p_screen)"
fmut "export over the row limit is allowed"                "$L" "if p_row_count > v_cap then" "if false then"
fmut "export system setting ignored"                       "$L" "v_cap := least(v_cap, 20000);" "v_cap := 20000;"
fmut "export details accept any key (rows could be logged)" "$L" "if not (k = any (c_keys)) then" "if false then"
fmut "inactive users may export"                           "$L" "if not app.is_active() then raise exception 'NOT_ACTIVE'" "if false then raise exception 'NOT_ACTIVE'"
fmut "days of inventory averaged instead of sum over sum"   "$C" "case when sum(units_sold_30d) > 0 then round(sum(quantity_on_hand) / (sum(units_sold_30d) / 30.0), 1) end as days_of_inventory" "round(avg(case when units_sold_30d > 0 then quantity_on_hand / (units_sold_30d / 30.0) end), 1) as days_of_inventory"
fmut "no sales reads as 0 days instead of empty"           "$C" "case when sum(units_sold_30d) > 0 then round(sum(quantity_on_hand) / (sum(units_sold_30d) / 30.0), 1) end as days_of_inventory" "coalesce(round(sum(quantity_on_hand) / nullif(sum(units_sold_30d) / 30.0, 0), 1), 0) as days_of_inventory"
fmut "stock filter keys not allow-listed"                  "$C" "if k not in ('organization','category') then" "if false then"
fmut "stock coverage ignores the organization slice"       "$C" "where (cardinality(v_org) = 0 or organization = any (v_org))
       and" "where"
fmut "stock coverage row limit not enforced"               "$C" "if v_n > p_limit then v_rows := v_rows - p_limit; end if;" "v_n := 0;"
fmut "stock coverage runs with the owner's rights"         "$C" " STABLE" " STABLE SECURITY DEFINER"
vmut "stock coverage loses the product's category"         "reporting.v_stock_coverage" "cat.category_name AS category" "sub.subcategory_name AS category"
mut  "inactive users can read the run history" \
  "drop policy report_run_select on app.report_run; create policy report_run_select on app.report_run for select to authenticated using (true)" \
  "drop policy report_run_select on app.report_run; create policy report_run_select on app.report_run for select to authenticated using ((select app.is_active()))"
mut  "signed-in users may edit the history" \
  "grant update on app.report_run to authenticated; create policy tmp_upd on app.report_run for update to authenticated using (true)" \
  "revoke update on app.report_run from authenticated; drop policy tmp_upd on app.report_run"
echo; echo "mutations caught: $caught / $total"; [ "$caught" = "$total" ]
