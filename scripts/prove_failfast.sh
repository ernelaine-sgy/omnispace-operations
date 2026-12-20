#!/usr/bin/env bash
# Proves a broken migration FAILS the run (the `|| true` lesson). Expects run_local_tests.sh to exit non-zero.
# The broken file sorts after every real migration, so the test database is left fully migrated for the next CI steps.
set -uo pipefail
cd "$(dirname "$0")/.."
echo "select * from definitely_missing_table;" > supabase/migrations/29991231999999_broken.sql
bash scripts/run_local_tests.sh >/tmp/failfast.log 2>&1; rc=$?
rm -f supabase/migrations/29991231999999_broken.sql
if [ $rc -ne 0 ]; then echo "PASS  broken migration failed the run (exit $rc)"; else echo "FAIL  broken migration was NOT detected"; exit 1; fi
