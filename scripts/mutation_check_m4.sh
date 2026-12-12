#!/usr/bin/env bash
# Each deliberate break of the warehouse must make supabase/tests/m4_warehouse.sql FAIL. Uses the disposable test
# database only (run scripts/run_local_tests.sh first). Exits non-zero if any break goes unnoticed.
cd "$(dirname "$0")/.."
D="psql -d omnispace_central_test -v ON_ERROR_STOP=1 -qAt"
caught=0; total=0
# A break counts as caught when the test run fails in any way (failed checks, or an error raised by a constraint).
check(){ out=$($D -f supabase/tests/m4_warehouse.sql 2>&1); rc=$?; total=$((total+1))
  if [ $rc -ne 0 ] || echo "$out" | grep -q "M4 TESTS FAILED"; then caught=$((caught+1)); echo "CAUGHT: $1  ->  $(echo "$out" | grep -o 'failed: .*' | cut -c1-140)"; else echo "MISSED: $1"; fi; }
mut(){ $D -c "$2" >/dev/null 2>&1 || echo "  (mutation SQL failed for: $1)"; check "$1"; $D -c "$3" >/dev/null 2>&1 || echo "  (restore failed for: $1)"; }
fmut(){ fn="$2"; orig=$($D -c "select pg_get_functiondef('$fn'::regprocedure)"); mod="${orig//"$3"/"$4"}"
  [ -n "${5:-}" ] && mod="${mod//"$5"/"$6"}"
  [ "$orig" = "$mod" ] && echo "  (substring not found for: $1)"
  echo "$mod" | $D -f - >/dev/null 2>&1; check "$1"; echo "$orig" | $D -f - >/dev/null 2>&1; }

V="integration._validate(text,jsonb,text,boolean)"
A="integration._apply(text,smallint,uuid,jsonb)"
fmut "missing cost silently becomes 0 instead of NULL"      "$A" "(r ->> 'unit_cost')::numeric, r ->> 'cost_basis',
      r ->> 'discount_basis'" "coalesce((r ->> 'unit_cost')::numeric, 0), 'standard',
      r ->> 'discount_basis'"
fmut "older versions overwrite newer ones (correction rule off)" "$A" \
  "if found and v_old.source_updated_at > v_upd then return 'unchanged'; end if;
    if v_del then
      if found then
        delete from core.fact_sales_line" \
  "if false then return 'unchanged'; end if;
    if v_del then
      if found then
        delete from core.fact_sales_line"
fmut "tombstones ignored"                                   "$A" "delete from core.fact_sales_line where sales_line_key = v_old.sales_line_key;" "null;"
fmut "returns load without their original sale (order match off)" "$A" \
  "if v_ck is null then raise exception 'ORDER_NOT_FOUND'" "if v_ck is null then v_ck := 1; end if; if false then raise exception 'ORDER_NOT_FOUND'"
fmut "negative net sales accepted"                          "$V" "array_append(e, 'NEGATIVE_NET')" "e"
fmut "organization code not checked"                        "$V" "array_append(e, 'ORG_MISMATCH')" "e"
fmut "require_unit_cost ignored"                            "$V" "elsif r ->> 'cost_basis' = 'not_tracked' and p_require_cost then" "elsif false then"
fmut "missing channel rejected instead of Unmapped"         "integration._channel_key(text,text)" "else 'Unmapped' end" "else null end"
fmut "orders dated by UTC instead of Manila"                "integration._manila_date(timestamp with time zone)" "at time zone 'Asia/Manila'" "at time zone 'UTC'"
fmut "reconciliation ignores the tolerance"                 "integration.reconcile(smallint,date[])" "<= v_tol and c.order_lines" "= 0 and c.order_lines"
fmut "reconciliation counts every status, not only Completed" "integration.reconcile(smallint,date[])" "and s.status_name = 'Completed'" ""
fmut "rejected rows not quarantined"                        "integration.load_page(uuid,jsonb)" \
  "insert into integration.quarantine_record (batch_id" "if false then insert into integration.quarantine_record (batch_id" \
  "where source_record_key is not null do nothing;" "where source_record_key is not null do nothing; end if;"
fmut "batch counters not updated"                           "integration.load_page(uuid,jsonb)" "records_rejected = records_rejected + n_rejected" "records_rejected = records_rejected"
fmut "loader runs against finished batches"                 "integration.load_page(uuid,jsonb)" "if b.status <> 'running' then" "if false then"
fmut "purge ignores the retention setting"                  "integration.purge_raw_records()" "make_interval(days => v_days)" "make_interval(days => 0)"
mut  "raw records readable by every active user" \
  "drop policy raw_record_select on integration.raw_record; create policy raw_record_select on integration.raw_record for select to authenticated using ((select app.is_active()))" \
  "drop policy raw_record_select on integration.raw_record; create policy raw_record_select on integration.raw_record for select to authenticated using ((select app.has_role('super_admin')))"
mut  "inactive users can read facts" \
  "drop policy active_read on core.fact_sales_line; create policy active_read on core.fact_sales_line for select to authenticated using (true)" \
  "drop policy active_read on core.fact_sales_line; create policy active_read on core.fact_sales_line for select to authenticated using ((select app.is_active()))"
mut  "worker may write facts directly" \
  "grant insert, update on core.fact_sales_line to omnispace_worker" \
  "revoke insert, update on core.fact_sales_line from omnispace_worker"
mut  "sales grain key dropped (duplicate order lines possible)" \
  "alter table core.fact_sales_line drop constraint fact_sales_line_grain" \
  "alter table core.fact_sales_line add constraint fact_sales_line_grain unique (org_key, source_order_id, line_no)"
echo; echo "mutations caught: $caught / $total"; [ "$caught" = "$total" ]
