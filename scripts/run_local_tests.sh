#!/usr/bin/env bash
# Clean-install test: builds a DISPOSABLE database, applies every migration in order, runs the audits and tests.
# Connection comes from the standard PGHOST/PGPORT/PGUSER/PGPASSWORD variables. Never point at a real project.
set -euo pipefail
cd "$(dirname "$0")/.."
DB=omnispace_central_test
P="psql -v ON_ERROR_STOP=1 -q"
$P -d postgres -c "drop database if exists $DB" -c "create database $DB"
$P -d $DB -f supabase/tests/local_stubs.sql
for f in $(ls supabase/migrations/*.sql | sort); do echo "apply ${f##*/}"; $P -d $DB -f "$f"; done
$P -d $DB -f scripts/audit-rls.sql
$P -d $DB -f supabase/tests/m1_foundation.sql
$P -d $DB -f supabase/tests/m2_auth.sql
$P -d $DB -f supabase/tests/m3_sync.sql
$P -d $DB -f supabase/tests/m4_warehouse.sql
$P -d $DB -f supabase/tests/m5_reporting.sql
$P -d $DB -f supabase/tests/m6_runner.sql
$P -d $DB -f supabase/tests/m31_target_month.sql
$P -d $DB -f supabase/tests/m32_key_counters.sql
$P -d $DB -f supabase/tests/m33_approve_zpu.sql
$P -d $DB -f supabase/tests/m35_store_push.sql
$P -d $DB -f supabase/tests/m40_decision.sql
$P -d $DB -f supabase/tests/m57_financial_kpis.sql
$P -d $DB -f supabase/tests/m58_system_review.sql
$P -d $DB -f supabase/tests/m59_freshness.sql
$P -d $DB -f supabase/tests/m60_top_customers.sql
$P -d $DB -f supabase/tests/m62_masked_names.sql
$P -d $DB -f supabase/tests/m63_forecasting_removed.sql
$P -d $DB -f supabase/tests/m64_screen_fixes.sql
echo "ALL MILESTONE 1 TO 6 AND MIGRATIONS 31 TO 35, 40 TO 42, 57 TO 64 CHECKS PASSED"
