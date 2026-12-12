#!/bin/bash
# Build each store's test database from a COPY of the approved baseline (the baseline itself is
# never written to), apply 030_omnispace_sync_access.sql twice (it must be re-runnable), and run
# the sync-access tests. Usage: run_sync_access_tests.sh <socket_dir> <port>
# Exit 0 only if every check passes for both stores.
set -euo pipefail
SOCK="$1"; PORT="$2"
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/../.." && pwd)"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
cp -r "$ROOT/baseline" "$WORK/baseline"
B="$WORK/baseline/approved_baseline"; S="$WORK/baseline/source_schema_references"
P="psql -h $SOCK -p $PORT -U postgres -v ON_ERROR_STOP=1 -q -X"
fail=0
for org in kpop progear; do
  echo "== $org: baseline build and adapter tests"
  if [ "$org" = kpop ]; then src="$S/KpopHAVEN"; else src="$S/ProGear/migrations"; fi
  bash "$B/task2_${org}_v1.3/run_all.sh" "$src" "$B/contract_v1.3" "$SOCK" "$PORT" | tail -1
  echo "== $org: apply 030 twice"
  $P -d "$org" -f "$ROOT/source_side/030_omnispace_sync_access.sql"
  $P -d "$org" -f "$ROOT/source_side/030_omnispace_sync_access.sql"
  is_kpop=false; [ "$org" = kpop ] && is_kpop=true
  out="$($P -d "$org" -t -A -v is_kpop=$is_kpop -f "$HERE/test_sync_access.sql")"
  echo "$out"
  echo "$out" | grep -q '^SYNC_ACCESS_RESULT [0-9]*/0$' || fail=1
done
echo "== 030 refuses to run without the adapter"
$P -d postgres -c "drop database if exists sync_noadapter" -c "create database sync_noadapter"
$P -d sync_noadapter -c "create schema auth; create table auth.users(id uuid primary key);" \
   -c "do \$\$ begin if not exists (select 1 from pg_roles where rolname='anon') then create role anon nologin; end if; end \$\$;"
if $P -d sync_noadapter -f "$ROOT/source_side/030_omnispace_sync_access.sql" 2>"$WORK/err.txt"; then
  echo "FAIL  030 ran without the adapter"; fail=1
else
  grep -q "Run the OmniSpace adapter" "$WORK/err.txt" && echo "PASS  030 refuses to run without the adapter" || { cat "$WORK/err.txt"; fail=1; }
fi
$P -d postgres -c "drop database sync_noadapter"
[ $fail = 0 ] && echo "ALL_SYNC_ACCESS_TESTS_PASSED" || echo "SYNC_ACCESS_TESTS_FAILED"
exit $fail
