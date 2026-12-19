#!/bin/bash
# Tests 040_omnispace_change_ping.sql on a throwaway database, then checks that the ping it builds is accepted by
# OmniSpace's /api/sync-hook logic (lib/syncHook.js) and that a wrong secret is refused.
# Usage: run_change_ping_tests.sh <host or socket dir> <port>      (needs psql, a postgres superuser, node 18+)
set -euo pipefail
export PGOPTIONS="-c client_min_messages=error"
HOST="$1"; PORT="$2"
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/../../.." && pwd)"
P="psql -h $HOST -p $PORT -U postgres -v ON_ERROR_STOP=1 -q -X"
SQL="$ROOT/source_side/zpu/040_omnispace_change_ping.sql"
RB="$ROOT/source_side/zpu/040_omnispace_change_ping_rollback.sql"
fail=0
pass() { echo "PASS  $1"; }
bad()  { echo "FAIL  $1"; fail=1; }

$P -d postgres -c "drop database if exists change_ping_test" -c "create database change_ping_test"
D="$P -d change_ping_test"

if $D -f "$SQL" 2>/dev/null; then bad "040 refuses to run without omnispace_api"; else pass "040 refuses to run without omnispace_api"; fi
$D -f "$HERE/fixture.sql"
if $D -f "$SQL" 2>/dev/null; then bad "040 refuses to run without pg_net"; else pass "040 refuses to run without pg_net"; fi
$D -f "$HERE/net_stub.sql"
$D -f "$SQL"
$D -f "$SQL"
pass "040 installs, and installs again over itself"

out="$($D -t -A -f "$HERE/test_change_ping.sql")"
echo "$out" | grep -v '^CHANGE_PING_RESULT'
echo "$out" | grep -q '^CHANGE_PING_RESULT [0-9]*/0$' || fail=1

# The ping as the database built it must pass the endpoint's check, unchanged.
$D -c "update omnispace_api.change_ping_state set last_ping_at = null" -c "update public.products set stock = stock + 1 where id = 1"
ping="$($D -t -A -f "$HERE/export_last_ping.sql")"
PING_JSON="$ping" node --input-type=module -e "
import { handleSyncHook } from '$ROOT/lib/syncHook.js';
const ping = JSON.parse(process.env.PING_JSON);
const secret = 'test-secret-0123456789-abcdefghijklmnop';
const calls = [];
const fetchImpl = async (url, opts) => {
  calls.push({ url, opts });
  if (opts.method === 'GET') return { ok: true, status: 200, json: async () => ({ workflow_runs: [] }) };
  return { ok: true, status: 204 };
};
const env = { OMNISPACE_SYNC_HOOK_ENABLED: 'true', OMNISPACE_SYNC_HOOK_SECRET_ZPU: secret, OMNISPACE_GITHUB_DISPATCH_TOKEN: 't' };
const good = await handleSyncHook({ body: ping.body, signatureHeader: ping.signature, env, fetchImpl, nowMs: Date.now() });
const wrong = await handleSyncHook({ body: ping.body, signatureHeader: ping.signature,
  env: { ...env, OMNISPACE_SYNC_HOOK_SECRET_ZPU: secret.replace('test', 'TEST') }, fetchImpl, nowMs: Date.now() });
const okGood = good.status === 202 && good.body.action === 'load_requested' && calls.some(c => c.opts.method === 'POST');
const okWrong = wrong.status === 401;
console.log((okGood ? 'PASS' : 'FAIL') + '  the database-built ping is accepted by /api/sync-hook and starts a load');
console.log((okWrong ? 'PASS' : 'FAIL') + '  the same ping is refused when the endpoint holds a different secret');
process.exit(okGood && okWrong ? 0 : 1);
" || fail=1

$D -f "$RB"
left="$($D -t -A -c "select (select count(*) from pg_trigger where tgname = 'omnispace_change_ping')
  + (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'omnispace_api' and p.proname like 'change_ping%')
  + (select count(*) from pg_tables where schemaname = 'omnispace_api' and tablename like 'change_ping%')")"
kept="$($D -t -A -c "select count(*) from public.products")"
[ "$left" = 0 ] && pass "rollback removes every trigger, function and table 040 made" || bad "rollback left $left objects"
[ "$kept" = 5 ] && pass "rollback keeps ZPU's own data (5 products)" || bad "rollback changed ZPU's data"
$D -f "$SQL" && pass "040 installs again after rollback"

$P -d postgres -c "drop database change_ping_test"
if [ "$fail" = 0 ]; then echo "CHANGE_PING_SUITE PASS"; else echo "CHANGE_PING_SUITE FAIL"; exit 1; fi
