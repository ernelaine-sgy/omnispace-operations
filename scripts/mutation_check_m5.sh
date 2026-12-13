#!/usr/bin/env bash
# Each deliberate break of the reporting layer must make supabase/tests/m5_reporting.sql FAIL (failed checks or an
# error). Uses the disposable test database only (run scripts/run_local_tests.sh first).
cd "$(dirname "$0")/.."
D="psql -d omnispace_central_test -v ON_ERROR_STOP=1 -qAt"
caught=0; total=0
check(){ out=$($D -f supabase/tests/m5_reporting.sql 2>&1); rc=$?; total=$((total+1))
  if [ $rc -ne 0 ] || echo "$out" | grep -q "M5 TESTS FAILED"; then caught=$((caught+1)); echo "CAUGHT: $1  ->  $(echo "$out" | grep -o 'failed: .*\|ERROR: .*' | head -1 | cut -c1-140)"; else echo "MISSED: $1"; fi; }
mut(){ $D -c "$2" >/dev/null 2>&1 || echo "  (mutation SQL failed for: $1)"; check "$1"; $D -c "$3" >/dev/null 2>&1 || echo "  (restore failed for: $1)"; }
fmut(){ fn="$2"; orig=$($D -c "select pg_get_functiondef('$fn'::regprocedure)"); mod="${orig//"$3"/"$4"}"
  [ -n "${5:-}" ] && mod="${mod//"$5"/"$6"}"
  [ "$orig" = "$mod" ] && echo "  (substring not found for: $1)"
  echo "$mod" | $D -f - >/dev/null 2>&1 || echo "  (mutated function did not compile: $1)"; check "$1"; echo "$orig" | $D -f - >/dev/null 2>&1; }
# views: substitute inside the stored definition (Postgres' normalized text), replace, test, restore
vmut(){ v="$2"; orig=$($D -c "select pg_get_viewdef('$v'::regclass)"); mod="${orig//"$3"/"$4"}"
  [ "$orig" = "$mod" ] && echo "  (substring not found for: $1)"
  $D -c "create or replace view $v with (security_invoker = true) as $mod" >/dev/null 2>&1 || echo "  (mutated view did not compile: $1)"
  check "$1"; $D -c "create or replace view $v with (security_invoker = true) as $orig" >/dev/null 2>&1 || echo "  (restore failed: $1)"; }

R="reporting.rebuild(smallint,text,integer[])"
fmut "summaries count every status, not only Completed"   "$R" "where f.org_key = p_org and f.date_key = any (p_dates) and s.status_name = 'Completed'
     group by f.date_key, f.org_key, f.channel_key" "where f.org_key = p_org and f.date_key = any (p_dates)
     group by f.date_key, f.org_key, f.channel_key"
fmut "missing cost summarized as 0 (A1 broken)"           "$R" "sum(f.cogs_php), sum(f.gross_profit_php)
      from core.fact_sales_line f join core.dim_order_status s using (status_key)
     where f.org_key = p_org and f.date_key = any (p_dates) and s.status_name = 'Completed'
     group by f.date_key, f.org_key, f.channel_key" "coalesce(sum(f.cogs_php), 0), coalesce(sum(f.gross_profit_php), 0)
      from core.fact_sales_line f join core.dim_order_status s using (status_key)
     where f.org_key = p_org and f.date_key = any (p_dates) and s.status_name = 'Completed'
     group by f.date_key, f.org_key, f.channel_key"
fmut "returns are deleted but never rebuilt"              "$R" \
  "insert into reporting.daily_returns (date_key" "if false then insert into reporting.daily_returns (date_key" \
  "from core.fact_returns where org_key = p_org and date_key = any (p_dates) group by date_key, org_key;" \
  "from core.fact_returns where org_key = p_org and date_key = any (p_dates) group by date_key, org_key; end if;"
fmut "old summary rows not deleted before a rebuild"      "$R" "delete from reporting.daily_org_channel   where org_key = p_org and date_key = any (p_dates);" "perform 1;"
fmut "refresh leaves the queue untouched"                 "reporting.refresh_changed()" "with taken as (delete from integration.changed_date returning org_key, fact, date_key)" "with taken as (select org_key, fact, date_key from integration.changed_date)"
vmut "KPIs ignore adjustments"                            "reporting.v_daily_kpis" "(COALESCE(s.net_sales_php, (0)::numeric) + COALESCE(a.adj_net_sales, (0)::numeric)) AS net_sales_php" "COALESCE(s.net_sales_php, (0)::numeric) AS net_sales_php"
vmut "margin divided by ALL net sales (uncosted revenue dilutes it)" "reporting.v_daily_kpis" "COALESCE(a.adj_cogs, (0)::numeric))) / s.net_sales_costed_php), 2)" "COALESCE(a.adj_cogs, (0)::numeric))) / s.net_sales_php), 2)"
vmut "channel share drops channels with no sales"        "reporting.v_channel_share_monthly" "CROSS JOIN types t)" "JOIN types t ON (EXISTS ( SELECT 1 FROM agg x WHERE x.org_key = m.org_key AND x.year_month = m.year_month AND x.channel_type = t.channel_type)))"
vmut "replenishment formula wrong"                       "reporting.v_inventory_current" "GREATEST(0, ((2 * i.reorder_level) - i.quantity_on_hand))" "GREATEST(0, (i.reorder_level - i.quantity_on_hand))"
vmut "attainment uses the wrong denominator"             "reporting.v_target_vs_actual" "END) / t.target_amount_php), 1)" "END) / 1000), 1)"
O="api.olap(text[],text[],text,date,date,jsonb,integer)"
fmut "OLAP dimension allow-list bypassed"                 "$O" "if d is null or not (d = any (c_dims)) then raise exception 'UNKNOWN_DIMENSION'" "if d is null then raise exception 'UNKNOWN_DIMENSION'"
fmut "OLAP filter keys not allow-listed"                  "$O" "if not (k = any (c_dims)) then raise exception 'UNKNOWN_FILTER_DIMENSION'" "if false then raise exception 'UNKNOWN_FILTER_DIMENSION'"
fmut "OLAP subtotal flags removed"                        "$O" "if p_mode <> 'group' then v_select" "if false then v_select"
fmut "OLAP runs with the owner's rights (RLS bypassed)"   "$O" " STABLE" " STABLE SECURITY DEFINER"
fmut "OLAP row limit not enforced"                        "$O" "if v_n > p_limit then v_rows := v_rows - (v_n - 1); end if;" "v_n := 0;"
fmut "inactive users may run OLAP"                        "$O" "if not coalesce((select app.is_active()), false) then" "if false then"
vmut "OLAP counts Pending and Cancelled orders"           "reporting.v_olap_sales" "AND (st.status_name = 'Completed'::text)" ""
mut  "inactive users can read summaries" \
  "drop policy active_read on reporting.daily_org_channel; create policy active_read on reporting.daily_org_channel for select to authenticated using (true)" \
  "drop policy active_read on reporting.daily_org_channel; create policy active_read on reporting.daily_org_channel for select to authenticated using ((select app.is_active()))"
mut  "signed-in users may edit summaries" \
  "grant delete on reporting.daily_org_channel to authenticated; create policy tmp_del on reporting.daily_org_channel for delete to authenticated using (true)" \
  "revoke delete on reporting.daily_org_channel from authenticated; drop policy tmp_del on reporting.daily_org_channel"
echo; echo "mutations caught: $caught / $total"; [ "$caught" = "$total" ]
