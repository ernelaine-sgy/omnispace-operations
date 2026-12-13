#!/bin/bash
# Mutation check for 030_omnispace_sync_access.sql: each mutation weakens the script in one way;
# the test suite must FAIL for every mutation. Usage: mutation_check_sync_access.sh <socket_dir> <port>
set -uo pipefail
SOCK="$1"; PORT="$2"
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/../.." && pwd)"
ORIG="$ROOT/source_side/030_omnispace_sync_access.sql"
WORK="$(mktemp -d)"; trap 'cp "$WORK/orig.sql" "$ORIG"; rm -rf "$WORK"' EXIT
cp "$ORIG" "$WORK/orig.sql"

mutate() { # name, python expression transforming s
  local name="$1" expr="$2"
  python3 -I -c "import sys; s=open(sys.argv[1]).read(); t=$expr; assert t!=s, 'mutation did not apply'; open(sys.argv[2],'w').write(t)" "$WORK/orig.sql" "$ORIG" || { echo "BROKEN MUTATION  $name"; return 2; }
  if bash "$HERE/run_sync_access_tests.sh" "$SOCK" "$PORT" >"$WORK/out.txt" 2>&1; then
    echo "SURVIVED  $name"; survived=$((survived+1))
  else
    echo "KILLED    $name"; killed=$((killed+1))
  fi
  cp "$WORK/orig.sql" "$ORIG"
}
killed=0; survived=0
mutate "gate skipped in get_page" "s.replace('''  perform omnispace_sync.assert_sync_user();
  return omnispace_api.get_page''', '''  return omnispace_api.get_page''')"
mutate "gate skipped in meta" "s.replace('''  perform omnispace_sync.assert_sync_user();
  return omnispace_api.meta();''', '''  return omnispace_api.meta();''')"
mutate "null user allowed" "s.replace('if v_uid is null\n     or not exists', 'if v_uid is not null and not exists')"
mutate "anon granted execute" "s.replace('grant execute on function omnispace_sync.meta() to authenticated;', 'grant execute on function omnispace_sync.meta() to authenticated, anon;\ngrant usage on schema omnispace_sync to anon;')"
mutate "PUBLIC keeps execute on get_page" "s.replace('revoke all on function omnispace_sync.get_page(text, text, text, text, integer) from public, anon, authenticated;', 'revoke all on function omnispace_sync.get_page(text, text, text, text, integer) from anon;')"
mutate "allow-list readable by authenticated" "s.replace('revoke all on table omnispace_sync.allowed_user from public, anon, authenticated;', 'revoke all on table omnispace_sync.allowed_user from public, anon;\ngrant select, insert on omnispace_sync.allowed_user to authenticated;\ncreate policy p on omnispace_sync.allowed_user for all to authenticated using (true) with check (true);')"
mutate "gate executable by authenticated" "s.replace('revoke all on function omnispace_sync.assert_sync_user() from public, anon, authenticated;', 'grant execute on function omnispace_sync.assert_sync_user() to authenticated;')"
mutate "allow-list row survives user deletion" "s.replace('references auth.users (id) on delete cascade', 'references auth.users (id) on delete set null')"
mutate "limit ignored" "s.replace('updated_until, \"limit\");', 'updated_until, 500);')"
mutate "wrapper not security definer search_path pinned" "s.replace('''language plpgsql stable security definer set search_path = '' as \$\$
begin
  perform omnispace_sync.assert_sync_user();
  return omnispace_api.meta();''', '''language plpgsql stable security definer as \$\$
begin
  perform omnispace_sync.assert_sync_user();
  return omnispace_api.meta();''')"
mutate "adapter grants opened to authenticated" "s.replace('grant usage on schema omnispace_sync to authenticated;', 'grant usage on schema omnispace_sync to authenticated;\ngrant usage on schema omnispace_api to authenticated;\ngrant execute on function omnispace_api.get_page(text,text,text,text,integer) to authenticated;')"
echo "MUTATION_RESULT killed=$killed survived=$survived"
[ "$survived" = 0 ]
