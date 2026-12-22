#!/usr/bin/env bash
# Proves a milestone rollback restores the exact pre-milestone database. Usage: test_rollback.sh m4|m5|m6|m31|m32|m33|m35
#   m4: A = clean install of migrations 1-20;  B = 1-25 with warehouse rows, then rollback_m4_warehouse.sql
#   m5: A = clean install of migrations 1-25;  B = 1-28 with warehouse rows and refreshed summaries, then rollback_m5_reporting.sql
#   m6: A = clean install of migrations 1-28;  B = 1-29 with warehouse rows, then rollback_m6_sync_runner.sql
#   m31: A = clean install of migrations 1-30; B = 1-31 with warehouse rows, then rollback_m31_contract_target_month.sql
#   m32: A = clean install of migrations 1-31; B = 1-32 with warehouse rows, then rollback_m32_loader_key_counters.sql
#   m33: A = clean install of migrations 1-32; B = 1-33 with warehouse rows, then rollback_m33_approve_zpu.sql
#   m40: A = clean install of migrations 1-33; B = 1-42 with warehouse rows, then rollback_m40_decision.sql (migrations 40 to 42)
#   m57: A = clean install of migrations 1-56; B = 1-57 with warehouse rows, then rollback_m57_financial_kpi_layer.sql
#   m58: A = clean install of migrations 1-57; B = 1-58 with warehouse rows, then rollback_m58_system_review_corrections.sql
#   m59: A = clean install of migrations 1-58; B = 1-59 with warehouse rows, then rollback_m59_data_freshness_and_sync_alerts.sql
#   m60: A = clean install of migrations 1-59; B = 1-60 with warehouse rows, then rollback_m60_top_customers_privacy.sql
#   m61: A = clean install of migrations 1-60; B = 1-61 with warehouse rows, then rollback_m61_top_customers_speed.sql
#   m62: A = clean install of migrations 1-61; B = 1-62 with warehouse rows, then rollback_m62_masked_customer_names.sql
#   m63: A = clean install of migrations 1-62; B = 1-63 with warehouse rows, then rollback_m63_remove_forecasting_and_risks.sql
#   m64: A = clean install of migrations 1-63; B = 1-64 with warehouse rows, then rollback_m64_screen_check_fixes.sql
#   both: A must equal B in every fingerprint category; then re-applying the milestone must pass its tests again.
# Local disposable databases only (PGHOST/PGPORT/PGUSER). Exit 0 only if everything holds.
set -uo pipefail
cd "$(dirname "$0")/.."
P="psql -v ON_ERROR_STOP=1 -q -X"
build(){ $P -d postgres -c "drop database if exists $1" -c "create database $1" >/dev/null
  $P -d "$1" -f supabase/tests/local_stubs.sql >/dev/null
  for f in $(ls supabase/migrations/*.sql | sort); do
    v=$(basename "$f" | cut -c1-14); [ "$v" -le "$2" ] && $P -d "$1" -f "$f" >/dev/null || true
  done; }
case "${1:-}" in
  m4) BEFORE=20261212000020; AFTER=20261212000025; RB=supabase/rollback/rollback_m4_warehouse.sql; T=supabase/tests/m4_warehouse.sql; TAG=M4; ACT=migration.rollback_m4_warehouse ;;
  m5) BEFORE=20261212000025; AFTER=20261212000028; RB=supabase/rollback/rollback_m5_reporting.sql; T=supabase/tests/m5_reporting.sql; TAG=M5; ACT=migration.rollback_m5_reporting ;;
  m6) BEFORE=20261212000028; AFTER=20261212000029; RB=supabase/rollback/rollback_m6_sync_runner.sql; T=supabase/tests/m6_runner.sql; TAG=M6; ACT=migration.rollback_m6_sync_runner ;;
  m31) BEFORE=20261212000030; AFTER=20261212000031; RB=supabase/rollback/rollback_m31_contract_target_month.sql; T=supabase/tests/m31_target_month.sql; TAG=M31; ACT=migration.rollback_m31_contract_target_month ;;
  m32) BEFORE=20261212000031; AFTER=20261212000032; RB=supabase/rollback/rollback_m32_loader_key_counters.sql; T=supabase/tests/m32_key_counters.sql; TAG=M32; ACT=migration.rollback_m32_loader_key_counters ;;
  m33) BEFORE=20261212000032; AFTER=20261212000033; RB=supabase/rollback/rollback_m33_approve_zpu.sql; T=supabase/tests/m33_approve_zpu.sql; TAG=M33; ACT=migration.rollback_m33_approve_zpu ;;
  m35) BEFORE=20261212000033; AFTER=20261212000035; RB=supabase/rollback/rollback_m35_store_realtime_push.sql; T=supabase/tests/m35_store_push.sql; TAG=M35; ACT=migration.rollback_m35_store_realtime_push ;;
  m40) BEFORE=20261212000035; AFTER=20261212000042; RB=supabase/rollback/rollback_m40_decision.sql; T=supabase/tests/m40_decision.sql; TAG=M40-42; ACT=migration.rollback_m40_decision ;;
  m57) BEFORE=20261221000056; AFTER=20261221000057; RB=supabase/rollback/rollback_m57_financial_kpi_layer.sql; T=supabase/tests/m57_financial_kpis.sql; TAG=M57; ACT=migration.rollback_m57_financial_kpi_layer ;;
  m58) BEFORE=20261221000057; AFTER=20261222000058; RB=supabase/rollback/rollback_m58_system_review_corrections.sql; T=supabase/tests/m58_system_review.sql; TAG=M58; ACT=migration.rollback_m58_system_review_corrections ;;
  m59) BEFORE=20261222000058; AFTER=20261222000059; RB=supabase/rollback/rollback_m59_data_freshness_and_sync_alerts.sql; T=supabase/tests/m59_freshness.sql; TAG=M59; ACT=migration.rollback_m59_data_freshness_and_sync_alerts ;;
  m60) BEFORE=20261222000059; AFTER=20261222000060; RB=supabase/rollback/rollback_m60_top_customers_privacy.sql; T=supabase/tests/m60_top_customers.sql; TAG=M60; ACT=migration.rollback_m60_top_customers_privacy ;;
  m61) BEFORE=20261222000060; AFTER=20261222000061; RB=supabase/rollback/rollback_m61_top_customers_speed.sql; T=supabase/tests/m60_top_customers.sql; TAG=M60; NTAG=M61; ACT=migration.rollback_m61_top_customers_speed ;;
  m62) BEFORE=20261222000061; AFTER=20261222000062; RB=supabase/rollback/rollback_m62_masked_customer_names.sql; T=supabase/tests/m62_masked_names.sql; TAG=M62; ACT=migration.rollback_m62_masked_customer_names ;;
  m63) BEFORE=20261222000062; AFTER=20261222000063; RB=supabase/rollback/rollback_m63_remove_forecasting_and_risks.sql; T=supabase/tests/m63_forecasting_removed.sql; TAG=M63; ACT=migration.rollback_m63_remove_forecasting_and_risks ;;
  m64) BEFORE=20261222000063; AFTER=20261222000064; RB=supabase/rollback/rollback_m64_screen_check_fixes.sql; T=supabase/tests/m64_screen_fixes.sql; TAG=M64; ACT=migration.rollback_m64_screen_check_fixes ;;
  *) echo "usage: $0 m4|m5|m6|m31|m32|m33|m35|m40|m57|m58|m59|m60|m61|m62|m63|m64"; exit 2 ;;
esac
pg_isready -q || { echo "FAIL  local Postgres is not reachable; nothing was tested"; exit 2; }
fail=0
build rb_before $BEFORE
build rb_after  $AFTER
# put real rows in the warehouse first, so the rollback is tested with data present
$P -d rb_after >/dev/null <<'SQL'
insert into integration.sync_batch (org_key, source_system_key, entity, run_type, updated_since, updated_until)
  select o.org_key, s.source_system_key, 'products', 'incremental', '2026-01-01', '2026-12-31'
  from org.organization o join org.source_system s using (org_key) where o.org_code = 'PSG';
update integration.sync_batch set status = 'running', started_at = now();
select integration.load_page(batch_id, jsonb_build_object('entity','products','contract_version','1.3','count',1,'data',
  jsonb_build_array(jsonb_build_object('source_product_id','P-1','product_name','Runner','list_price','1.00','unit_cost',null,
  'cost_basis','not_tracked','is_active',true,'source_updated_at','2026-11-01T00:00:00.000Z')))) from integration.sync_batch;
update integration.sync_batch set status = 'succeeded', finished_at = now();
SQL
[ "$TAG" != M4 ] && $P -d rb_after -c "select reporting.refresh_changed()" >/dev/null
echo "warehouse rows before rollback: $(psql -X -At -d rb_after -c 'select count(*) from core.dim_product')"
$P -d rb_after -f $RB >/dev/null || { echo "FAIL  rollback script errored"; fail=1; }
A=$(psql -X -d rb_before -f scripts/schema_fingerprint.sql); B=$(psql -X -d rb_after -f scripts/schema_fingerprint.sql)
diffs=$(diff <(echo "$A") <(echo "$B") | grep '^[<>]' | cut -c3- | cut -d'|' -f1 | sort -u | tr '\n' ' ')
if [ "$(echo "$A" | grep -c '|[0-9a-f]\{32\}$')" != 11 ]; then echo "FAIL  fingerprint incomplete (expected 11 categories)"; fail=1
elif [ "$A" = "$B" ]; then echo "PASS  after rollback, every fingerprint (functions, relations, columns, constraints, indexes, policies, triggers, views, schemas, settings, organizations) equals the pre-$TAG install"
else echo "FAIL  fingerprints differ after rollback: $diffs"; fail=1; fi
[ "$(psql -X -At -d rb_after -c "select count(*) from audit.audit_log where action = '$ACT'")" = 1 ] \
  && echo "PASS  the rollback is recorded in the audit log" || { echo "FAIL  rollback not audited"; fail=1; }
[ "$(psql -X -At -d rb_after -c "select count(*) from integration.sync_batch")" = 1 ] \
  && echo "PASS  sync batches (M3, append-only) are kept" || { echo "FAIL  sync batches lost"; fail=1; }
second=$($P -d rb_after -f $RB 2>&1)
if echo "$second" | grep -q "${NTAG:-$TAG} is not installed here; nothing to roll back"; then echo "PASS  running the rollback a second time is refused (nothing to roll back)"
else echo "FAIL  second rollback was not refused for the right reason: $(echo "$second" | head -1)"; fail=1; fi
# roll forward again
for f in $(ls supabase/migrations/*.sql | sort); do v=$(basename "$f" | cut -c1-14); [ "$v" -gt $BEFORE ] && [ "$v" -le $AFTER ] && $P -d rb_after -f "$f" >/dev/null; done
full=$(psql -X -q -d rb_after -f $T 2>&1)
out=$(echo "$full" | grep -o "$TAG acceptance checks: .*\\|$TAG TESTS FAILED.*\\|ERROR: .*" | head -1)
[[ "$out" == "$TAG acceptance checks: "*" 0 failed" ]] && echo "PASS  re-applying the milestone after the rollback works ($out)" || { echo "FAIL  roll forward: $out"; fail=1; }
$P -d postgres -c "drop database rb_before" -c "drop database rb_after" >/dev/null
[ $fail = 0 ] && echo "ROLLBACK_TEST_PASSED" || echo "ROLLBACK_TEST_FAILED"
exit $fail
