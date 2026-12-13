#!/usr/bin/env bash
# Deliberate breaks of the runner CODE (TypeScript). Each must make supabase/functions/sync-runner/test/run_tests.mjs
# fail. Slow (about 3.5 minutes per break: the adapters' 60-second settle window is waited out twice). Local only.
# Usage: mutation_check_runner.sh <socket_dir> <port>
set -uo pipefail
cd "$(dirname "$0")/.."
SOCK="$1"; PORT="$2"; F=supabase/functions/sync-runner
BK="$(mktemp -d)"; cp $F/runner.ts $F/source.ts "$BK/"
trap 'cp "$BK/runner.ts" "$BK/source.ts" $F/; rm -rf "$BK"' EXIT
caught=0; total=0
# A mutation only counts as caught if the UNMODIFIED code passes first (a crashing harness must not look like a catch).
ref=$(cd $F/test && timeout 580 node run_tests.mjs "$SOCK" "$PORT" 2>&1 | grep -o 'RUNNER_RESULT [0-9]*/[0-9]*')
if [[ "$ref" != "RUNNER_RESULT "*"/0" ]]; then echo "REFERENCE RUN DID NOT PASS (${ref:-crashed}): fix the harness first"; exit 2; fi
echo "reference run: $ref"
mutate(){ # name, file, python expression on s
  cp "$BK/runner.ts" "$BK/source.ts" $F/
  python3 -I -c "import sys; p=sys.argv[1]; s=open(p).read(); t=$3; assert t!=s, 'mutation did not apply'; open(p,'w').write(t)" "$F/$2" \
    || { echo "BROKEN MUTATION  $1"; return; }
  total=$((total+1))
  out=$(cd $F/test && timeout 580 node run_tests.mjs "$SOCK" "$PORT" 2>&1); last=$(echo "$out" | grep -o 'RUNNER_RESULT [0-9]*/[0-9]*')
  if [ -z "$last" ]; then echo "INVALID: $1 (the test run crashed instead of reporting; not counted as caught)"; return; fi
  if [[ "$last" == "RUNNER_RESULT "*"/0" ]]; then echo "MISSED: $1"; else caught=$((caught+1)); echo "CAUGHT: $1  ->  $last $(echo "$out" | grep '^FAIL' | head -1 | cut -c1-110)"; fi
}
mutate "transient failures are not retried" source.ts "s.replace('if (TRANSIENT.has(res.status) && attempt < this.o.maxRetries)', 'if (false)')"
mutate "a budget stop is recorded as a complete window (rows skipped)" runner.ts "s.replace('[batch, stopped === null]', '[batch, true]')"
mutate "a failed sign-in is reported as success" runner.ts "s.replace('res.error_code = e instanceof SyncError ? e.code : \"RUNNER_ERROR\";', 'res.ok = true; return res;')"
cp "$BK/runner.ts" "$BK/source.ts" $F/
echo; echo "mutations caught: $caught / $total"; [ "$caught" = "$total" ]
