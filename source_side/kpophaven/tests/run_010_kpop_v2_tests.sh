#!/usr/bin/env bash
# Local tests for source_side/kpophaven/010_kpop_change_tracking.sql (version 2) against K-POP HAVEN PH's final schema.
# LOCAL PostgreSQL only; never a real project. Usage:
#   run_010_kpop_v2_tests.sh <KPOP_HAVEN_PH_FINAL_SCHEMA.sql> <socket_dir> <port>
#
# The submitted schema does not execute as delivered (two REVOKE ... ON SEQUENCE statements name TABLES:
# kph_private.audit_log and kph_private.development_expiry_runs). The test builds from a COPY with exactly those two
# lines removed, and checks that nothing else was changed in the copy.
set -uo pipefail
SCHEMA="$1"; SOCK="$2"; PORT="$3"
HERE="$(cd "$(dirname "$0")" && pwd)"; V2="$HERE/../010_kpop_change_tracking.sql"; RB="$HERE/../010_kpop_change_tracking_rollback.sql"
OLD="$HERE/../../../baseline/approved_baseline/task2_kpop_v1.3/sql/010_kpop_change_tracking.sql"
P="psql -h $SOCK -p $PORT -U postgres -X -q -v ON_ERROR_STOP=1"; Q="psql -h $SOCK -p $PORT -U postgres -X -At"
export PGOPTIONS="-c client_min_messages=warning"
pass=0; fail=0
ok(){ if [ "$1" = 0 ]; then echo "PASS  $2"; pass=$((pass+1)); else echo "FAIL  $2${3:+   [$3]}"; fail=$((fail+1)); fi; }
eq(){ [ "$1" = "$2" ] && ok 0 "$3" || ok 1 "$3" "expected '$2', got '$1'"; }

WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
cp "$SCHEMA" "$WORK/schema.sql"
echo "schema sha256: $(sha256sum "$SCHEMA" | cut -c1-64)"
grep -n 'REVOKE ALL PRIVILEGES ON SEQUENCE "kph_private"."audit_log" \|REVOKE ALL PRIVILEGES ON SEQUENCE "kph_private"."development_expiry_runs" ' "$WORK/schema.sql" | cut -d: -f1 > "$WORK/bad"
eq "$(wc -l < "$WORK/bad")" 2 "the submitted schema has exactly 2 REVOKE ... ON SEQUENCE statements that name tables"
sed -i "$(paste -sd';' "$WORK/bad" | sed 's/;/d;/g')d" "$WORK/schema.sql"
eq "$(diff "$SCHEMA" "$WORK/schema.sql" | grep -c '^<')" 2 "the local copy differs from the submission by exactly those 2 removed lines"

build(){ $P -d postgres -c "drop database if exists $1" -c "create database $1" >/dev/null
  $P -d "$1" -f "$HERE/supabase_stubs.sql" >/dev/null && $P -d "$1" -f "$WORK/schema.sql" >/dev/null; }
# catalog fingerprint of everything the application owns (+ omnispace_api), by category
FP="select cat, md5(string_agg(x, ',' order by x)) from (
  select 'columns' cat, table_schema||'.'||table_name||'.'||column_name||':'||data_type||':'||is_nullable||':'||coalesce(column_default,'') x from information_schema.columns where table_schema in ('public','kph_private','omnispace_api')
  union all select 'constraints', conrelid::regclass||':'||conname||':'||pg_get_constraintdef(oid) from pg_constraint where connamespace in ('public'::regnamespace,'kph_private'::regnamespace)
  union all select 'triggers', tgrelid::regclass||':'||tgname from pg_trigger where not tgisinternal
  union all select 'functions', p.oid::regprocedure::text||':'||md5(p.prosrc)||':'||coalesce(array_to_string(p.proconfig,','),'')||':'||coalesce(array_to_string(p.proacl,','),'') from pg_proc p where p.pronamespace::regnamespace::text in ('public','kph_private','omnispace_api')
  union all select 'policies', schemaname||'.'||tablename||':'||policyname||':'||coalesce(qual,'')||':'||coalesce(with_check,'') from pg_policies
  union all select 'table_grants', c.oid::regclass||':'||coalesce(array_to_string(c.relacl,','),'') from pg_class c where c.relnamespace in ('public'::regnamespace,'kph_private'::regnamespace) and c.relkind in ('r','v','S')
  union all select 'column_grants', grantee||':'||table_name||'.'||column_name||':'||privilege_type from information_schema.column_privileges where table_schema in ('public','kph_private') and grantee in ('anon','authenticated','service_role')
  union all select 'schemas', nspname||':'||coalesce(array_to_string(nspacl,','),'') from pg_namespace where nspname not like 'pg_%' and nspname <> 'information_schema'
  union all select 'indexes', indexrelid::regclass::text from pg_index where indrelid::regclass::text not like 'pg_%'
  union all select 'triggers', '' union all select 'column_grants', ''
) s group by cat order by cat"

# ---------------------------------------------------------------- 1. the old script cannot run on the final schema
build kt_old || { echo "FAIL  final schema did not build"; exit 1; }
out=$($P -d kt_old -f "$OLD" 2>&1); rc=$?
[ $rc -ne 0 ] && echo "$out" | grep -q 'column "order_date" does not exist'; ok $? "the OLD 010 (baseline v1.3) fails on the final schema: column \"order_date\" does not exist"
eq "$($Q -d kt_old -c "select count(*) from information_schema.columns where table_schema='public' and column_name='updated_at'")" 0 "... and its failure leaves nothing behind (one transaction)"

# ---------------------------------------------------------------- 2. version 2: structure, grants, idempotence
build kt_v2 >/dev/null; $P -d kt_v2 -f "$HERE/fixture.sql" >/dev/null; ok $? "fictional fixture rows load into the final schema (before 010)"
BEFORE=$($Q -d kt_v2 -c "$FP")
$P -d kt_v2 -f "$V2" >/dev/null 2>"$WORK/err"; ok $? "version 2 applies cleanly to the final schema" "$(head -2 "$WORK/err")"
AFTER1=$($Q -d kt_v2 -c "$FP")
$P -d kt_v2 -f "$V2" >/dev/null 2>"$WORK/err"; ok $? "version 2 runs a second time without error"
eq "$($Q -d kt_v2 -c "$FP")" "$AFTER1" "a second run changes nothing (every catalog fingerprint equal)"
eq "$($Q -d kt_v2 -c "select count(*) from information_schema.columns where table_schema='public' and column_name='omnispace_updated_at' and is_nullable='NO' and column_default='now()'")" 9 "9 tables have omnispace_updated_at NOT NULL DEFAULT now()"
eq "$($Q -d kt_v2 -c "select count(*) from pg_trigger where tgname='omnispace_touch_updated_at' and tgenabled='O'")" 9 "9 change-tracking triggers, enabled"
eq "$($Q -d kt_v2 -c "select count(*) from pg_trigger where tgname='omnispace_log_deleted_row'")" 6 "6 deletion-log triggers"
eq "$($Q -d kt_v2 -c "select count(*) from pg_trigger where tgname='catalog_attachment_guard'")" 1 "the application's own trigger is untouched"
for cat in constraints policies table_grants column_grants; do
  eq "$(echo "$AFTER1" | grep "^$cat|")" "$(echo "$BEFORE" | grep "^$cat|")" "unchanged by 010: $cat"
done
eq "$($Q -d kt_v2 -c "select count(*) from pg_proc p where p.pronamespace::regnamespace::text in ('public','kph_private') and md5(p.prosrc)||coalesce(array_to_string(p.proacl,','),'') is not null")" \
   "$($Q -d kt_old -c "select count(*) from pg_proc p where p.pronamespace::regnamespace::text in ('public','kph_private')")" "no application function added or removed"
eq "$($Q -d kt_v2 -c "select count(*) from pg_proc where pronamespace::regnamespace::text='omnispace_api' and proconfig @> array['search_path=\"\"']")" 2 "both OmniSpace trigger functions pin an empty search_path"
eq "$($Q -d kt_v2 -c "select count(*) from information_schema.role_table_grants where table_schema='omnispace_api' and grantee in ('anon','authenticated','PUBLIC')")" 0 "no API role can read the deletion log"
eq "$($Q -d kt_v2 -c "select has_schema_privilege('anon','omnispace_api','usage')::text || has_schema_privilege('authenticated','omnispace_api','usage')::text")" "falsefalse" "anon and authenticated have no usage on omnispace_api"
eq "$($Q -d kt_v2 -c "select relrowsecurity from pg_class where oid='omnispace_api.deleted_row'::regclass")" t "the deletion log has RLS on (no policies)"

# ---------------------------------------------------------------- 3. backfill is honest
eq "$($Q -d kt_v2 -c "select omnispace_updated_at at time zone 'Asia/Manila' from public.orders where reference='KPH-TEST-1'")" "2026-12-02 09:00:00" "order backfill = its last order event (2026-12-02 09:00 Manila), not placed_at and not now"
eq "$($Q -d kt_v2 -c "select count(*) from public.order_items i join public.orders o on o.id=i.order_id where i.omnispace_updated_at = o.omnispace_updated_at")" 2 "order line backfill = the parent order's value"
eq "$($Q -d kt_v2 -c "select omnispace_updated_at at time zone 'Asia/Manila' from public.claims")" "2026-12-04 08:00:00" "claim backfill = its inspection time"

# ---------------------------------------------------------------- 4. behaviour after install
T0=$($Q -d kt_v2 -c "select omnispace_updated_at from public.orders where reference='KPH-TEST-1'")
$Q -d kt_v2 -c "update public.orders set fulfillment='ready_for_pickup' where reference='KPH-TEST-1'" >/dev/null
eq "$($Q -d kt_v2 -c "select omnispace_updated_at > '$T0'::timestamptz and omnispace_updated_at <= now() from public.orders where reference='KPH-TEST-1'")" t "a status change moves the order's omnispace_updated_at forward"
eq "$($Q -d kt_v2 -c "select count(*) from public.order_items where omnispace_updated_at = '$T0'::timestamptz")" 2 "... and leaves its lines alone (the adapter takes the later of order and line)"
$Q -d kt_v2 -c "update public.products set name = name || ' (re-titled)'" >/dev/null
eq "$($Q -d kt_v2 -c "select (omnispace_updated_at > now() - interval '1 minute')::text from public.products")" true "a product edit is stamped"
$Q -d kt_v2 -c "update public.products set omnispace_updated_at = '2000-01-01'" >/dev/null
eq "$($Q -d kt_v2 -c "select (omnispace_updated_at > '2001-01-01')::text from public.products")" true "the stamp cannot be set by hand to an old time (the trigger overrides it)"
$Q -d kt_v2 -c "insert into public.inventory (branch_id, variant_id, on_hand, reserved) values ('b0000000-0000-4000-8000-000000000001','e0000000-0000-4000-8000-000000000002', 3, 0)" >/dev/null
eq "$($Q -d kt_v2 -c "select count(*) from public.inventory where omnispace_updated_at is not null")" 2 "a new row is stamped on insert without naming the column (application inserts keep working)"
$Q -d kt_v2 -c "delete from public.order_items where variant_id='e0000000-0000-4000-8000-000000000002'" >/dev/null
eq "$($Q -d kt_v2 -c "select table_name||'|'||row_key from omnispace_api.deleted_row")" "order_items|f0000000-0000-4000-8000-000000000001:e0000000-0000-4000-8000-000000000002" "a deleted order line is logged under its (order_id:variant_id) key"
out=$($Q -d kt_v2 -c "delete from public.product_variants where id='e0000000-0000-4000-8000-000000000001'" 2>&1)
echo "$out" | grep -q "violates foreign key constraint"; ok $? "a variant that was sold still cannot be deleted (the application's foreign keys are unchanged)"

# ---------------------------------------------------------------- 5. rollback returns the schema exactly to before
build kt_rb >/dev/null; $P -d kt_rb -f "$HERE/fixture.sql" >/dev/null
RB0=$($Q -d kt_rb -c "$FP")
$P -d kt_rb -f "$V2" >/dev/null && $P -d kt_rb -f "$RB" >/dev/null; ok $? "rollback runs"
eq "$($Q -d kt_rb -c "$FP")" "$RB0" "after rollback every catalog fingerprint (columns, constraints, triggers, functions, policies, grants, schemas, indexes) equals the original"
eq "$($Q -d kt_rb -c "select count(*) from pg_namespace where nspname='omnispace_api'")" 0 "the omnispace_api schema is removed when nothing else uses it"
$P -d kt_rb -f "$RB" >/dev/null; ok $? "a second rollback is harmless"
eq "$($Q -d kt_rb -c "select count(*)||':'||sum(subtotal_centavos) from public.orders")" "1:157000" "application data is untouched by install + rollback"

$P -d postgres -c "drop database kt_old" -c "drop database kt_v2" -c "drop database kt_rb" >/dev/null
echo; echo "KPOP_010_V2_RESULT $pass/$fail"; [ $fail = 0 ]
