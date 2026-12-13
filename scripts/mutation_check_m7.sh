#!/usr/bin/env bash
# Each deliberate break of migration 30 must make supabase/tests/m7_data_integration.sql FAIL.
cd "$(dirname "$0")/.."
D="psql -d omnispace_central_test -v ON_ERROR_STOP=1 -qAt"
caught=0; total=0
check(){ out=$($D -f supabase/tests/m7_data_integration.sql 2>&1); rc=$?; total=$((total+1))
  if [ $rc -ne 0 ] || echo "$out" | grep -q "M7 TESTS FAILED"; then caught=$((caught+1)); echo "CAUGHT: $1"; else echo "MISSED: $1"; fi; }
fmut(){ fn="$2"; orig=$($D -c "select pg_get_functiondef('$fn'::regprocedure)"); mod="${orig//"$3"/"$4"}"
  [ "$orig" = "$mod" ] && echo "  (substring not found for: $1)"
  echo "$mod" | $D -f - >/dev/null 2>&1 || echo "  (mutated function did not compile: $1)"; check "$1"; echo "$orig" | $D -f - >/dev/null 2>&1; }
O="api.admin_connection_overview()"
fmut "Executives may read connection details" "$O" "if not app.has_role('super_admin') then" "if not app.is_active() then"
fmut "the full publishable key is returned"   "$O" "else left(c.publishable_key, 18) || '…' || right(c.publishable_key, 4) end" "else c.publishable_key end"
fmut "the pending organization is hidden"     "$O" "left join org.org_connection c on c.org_key = o.org_key" "join org.org_connection c on c.org_key = o.org_key"
fmut "Sync now not reflected in next sync"    "$O" "or c.sync_requested_at is not null" ""
fmut "next sync not rounded to the 5-minute tick" "$O" "- interval '1 microsecond',
                        timestamptz '2000-01-01') + interval '5 minutes' end" "- interval '1 microsecond',
                        timestamptz '2000-01-01') end"
echo; echo "mutations caught: $caught / $total"; [ "$caught" = "$total" ]
