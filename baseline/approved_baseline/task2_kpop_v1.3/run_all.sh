#!/bin/bash
# Rebuild the KpopHAVEN test database from scratch and run the adapter tests.
# Usage: run_all.sh <kpop_migrations_dir> <contract_dir> <socket_dir> <port>
set -euo pipefail
SRC="$1"; CONTRACT="$2"; SOCK="$3"; PORT="$4"; HERE="$(cd "$(dirname "$0")" && pwd)"
P="psql -h $SOCK -p $PORT -U postgres -v ON_ERROR_STOP=1 -q"
$P -d postgres -c "drop database if exists kpop" -c "create database kpop"
$P -d kpop <<'SQL'
do $$ begin
  if not exists (select 1 from pg_roles where rolname='anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname='authenticated') then create role authenticated nologin; end if;
  if not exists (select 1 from pg_roles where rolname='service_role') then create role service_role nologin bypassrls; end if;
end $$;
create schema if not exists auth;
create table if not exists auth.users (id uuid primary key default gen_random_uuid(), email text);
create or replace function auth.uid() returns uuid language sql stable as $f$ select nullif(current_setting('request.jwt.claim.sub', true),'')::uuid $f$;
SQL
for f in schema.sql seed.sql migration.sql migration_2.sql; do $P -d kpop -f "$SRC/$f"; done
$P -d kpop -f "$HERE/sql/010_kpop_change_tracking.sql"
$P -d kpop -f "$HERE/sql/020_omnispace_api_adapter.sql"  
$P -d kpop -f "$HERE/tests/seed_sample.sql"              
python3 -I "$HERE/tests/test_kpop_adapter.py" "$CONTRACT" "$SOCK" "$PORT" "$HERE/out"
