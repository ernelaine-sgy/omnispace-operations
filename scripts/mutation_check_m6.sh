#!/usr/bin/env bash
# Each deliberate break of the sync runner's SQL side (migration 29) must make supabase/tests/m6_runner.sql FAIL.
# Disposable test database only (run scripts/run_local_tests.sh first).
cd "$(dirname "$0")/.."
D="psql -d omnispace_central_test -v ON_ERROR_STOP=1 -qAt"
caught=0; total=0
check(){ out=$($D -f supabase/tests/m6_runner.sql 2>&1); rc=$?; total=$((total+1))
  if [ $rc -ne 0 ] || echo "$out" | grep -q "M6 TESTS FAILED"; then caught=$((caught+1)); echo "CAUGHT: $1  ->  $(echo "$out" | grep -o 'failed: .*\|ERROR: .*' | head -1 | cut -c1-140)"; else echo "MISSED: $1"; fi; }
mut(){ $D -c "$2" >/dev/null 2>&1 || echo "  (mutation SQL failed for: $1)"; check "$1"; $D -c "$3" >/dev/null 2>&1 || echo "  (restore failed for: $1)"; }
fmut(){ fn="$2"; orig=$($D -c "select pg_get_functiondef('$fn'::regprocedure)"); mod="${orig//"$3"/"$4"}"
  [ "$orig" = "$mod" ] && echo "  (substring not found for: $1)"
  echo "$mod" | $D -f - >/dev/null 2>&1 || echo "  (mutated function did not compile: $1)"; check "$1"; echo "$orig" | $D -f - >/dev/null 2>&1; }
C="api.admin_configure_connection(text,text,text,text,text)"
fmut "secret keys accepted"                          "$C" "if coalesce(p_publishable_key, '') like 'sb_secret_%' then" "if false then"
fmut "service_role JWTs accepted"                    "$C" "v_claims ->> 'role' is distinct from 'anon'" "false"
fmut "password written into the audit log"           "$C" "'password', 'stored in Vault (not logged)'" "'password', p_sync_password"
fmut "configuring without the admin/MFA gate"        "$C" "perform app.admin_gate();" "perform 1;"
fmut "a second Vault secret on every reconfigure"    "$C" "if v_secret is null then" "if true then"
fmut "credentials for a disabled connection"         "integration.connection_credentials(smallint)" "if not found or not c.is_enabled or c.transport <> 'data_api' then" "if not found then"
mut  "signed-in users may read connection credentials" \
  "grant execute on function integration.connection_credentials(smallint) to authenticated" \
  "revoke execute on function integration.connection_credentials(smallint) from authenticated"
fmut "adapter organization code not checked"         "integration.record_capability(smallint,jsonb)" "if p_meta ->> 'organization_code' is distinct from v_code then" "if false then"
fmut "watermark ignored (rescans empty windows)"     "integration.next_window(smallint,text)" "when c.cursor_updated_at is null or w.scanned_until > c.cursor_updated_at then" "when false then"
fmut "cursor may move backwards inside a batch"      "integration.record_cursor(uuid,timestamp with time zone,text)" "raise exception 'CURSOR_REGRESSION_IN_BATCH'" "return; raise exception 'CURSOR_REGRESSION_IN_BATCH'"
fmut "watermark advanced after a budget stop"        "integration.finish_batch(uuid,text,boolean)" "if p_window_complete then" "if true then"
fmut "failed batches advance the checkpoint"         "integration.finish_batch(uuid,text,boolean)" "if b.status <> 'failed' then" "if true then"
fmut "schedule ignored (always due)"                 "integration.due_connections(timestamp with time zone)" "or c.last_success_at + make_interval(mins => c.schedule_minutes) <= p_now)" "or true)"
fmut "Sync now ignored"                              "integration.due_connections(timestamp with time zone)" "or c.sync_requested_at is not null" ""
fmut "stale after one interval instead of two"       "integration.mark_stale(timestamp with time zone)" "make_interval(mins => 2 * schedule_minutes)" "make_interval(mins => schedule_minutes)"
fmut "a run with work left is not kept due"          "integration.finish_run(smallint,boolean,text,boolean)" "when p_ok and p_more_pending then now()" "when false then now()"
fmut "enabling leaves the source system inactive"    "api.admin_set_connection_enabled(text,boolean)" "update org.source_system set is_active = p_enabled where org_key = v_org;" ""
echo; echo "mutations caught: $caught / $total"; [ "$caught" = "$total" ]
