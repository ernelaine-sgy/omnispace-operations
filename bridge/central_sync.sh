#!/usr/bin/env bash
# Warehouse bridge: copies what the warehouse loader stored in omnispace_wh (the omnispace-demo-orgs project) into the
# central warehouse (core.* and reporting.*), which is what the website reads. Closes gap L2 in
# docs/system-specification.md: the loader keeps pulling from each store; this hands every stored record to the
# central integration.load_page, the same entry point the sync runner uses, so validation, quarantine, corrections,
# tombstones, reconciliation and the reporting summaries all follow the central rules.
#
#   OMNISPACE_WAREHOUSE_DSN   the loader's warehouse (read only here)
#   OMNISPACE_CENTRAL_DSN     the central project, as its owner role (Supabase Session pooler string). Every warehouse
#                             call runs after SET LOCAL ROLE omnispace_worker (granted by migration 29).
#   OMNISPACE_BRIDGE_ORGS     organizations to copy, default "KPOP PSG" (each must be registered centrally)
#   OMNISPACE_BRIDGE_PAGE_SIZE  records per page, 1 to 1000, default 500
#   OMNISPACE_BRIDGE_RELOAD   optional "ORG:entity" pairs (for example "PSG:order_lines PSG:returns") to read again from
#                             the start of the warehouse, after records were quarantined by a central fault that is now
#                             fixed. Loading is idempotent (each record replaces itself by its source id).
#
# Needs only psql. Prints one status line per organization and entity: no counts, no data, no host names, because
# the repository's job logs are public. Exit code 0 ok, 1 failed.
set -uo pipefail

: "${OMNISPACE_WAREHOUSE_DSN:?OMNISPACE_WAREHOUSE_DSN is not set}"
: "${OMNISPACE_CENTRAL_DSN:?OMNISPACE_CENTRAL_DSN is not set}"
ORGS="${OMNISPACE_BRIDGE_ORGS:-KPOP PSG}"
PAGE_SIZE="${OMNISPACE_BRIDGE_PAGE_SIZE:-500}"
HERE="$(cd "$(dirname "$0")" && pwd)"
# Contract order: products before the lines that name them, sale lines before the returns that point at them.
ENTITIES="products order_lines returns inventory_snapshots expenses targets control_totals"

declare -A TABLE=([products]=product [order_lines]=order_line [returns]=return_line
                  [inventory_snapshots]=inventory_snapshot [expenses]=expense [targets]=target
                  [control_totals]=control_total)

RELOAD=" ${OMNISPACE_BRIDGE_RELOAD:-} "
for pair in $RELOAD; do
  [[ "$pair" =~ ^[A-Z]{2,10}:[a-z_]+$ && " $ENTITIES " == *" ${pair#*:} "* ]] || { echo "OMNISPACE_BRIDGE_RELOAD: '$pair' is not ORG:entity"; exit 1; }
done
[[ "$PAGE_SIZE" =~ ^[0-9]+$ ]] && (( PAGE_SIZE >= 1 && PAGE_SIZE <= 1000 )) || { echo "OMNISPACE_BRIDGE_PAGE_SIZE must be 1 to 1000"; exit 1; }

ERR="$(mktemp)"; trap 'rm -f "$ERR"' EXIT
PSQL=(psql -X -q -At -v ON_ERROR_STOP=1)

# Print only a fixed sentence or a short error code, never the database's own message (it can name hosts).
explain() {
  local where="$1"
  local why=""
  if grep -qi "password authentication failed" "$ERR"; then why="the database refused the password in the string"
  elif grep -qiE "Tenant or user not found|role \".*\" does not exist" "$ERR"; then why="the pooler does not know the user name; it must be postgres.<project ref>"
  elif grep -qi "could not translate host" "$ERR"; then why="the host name in the string was not found"
  elif grep -qiE "Network is unreachable|Cannot assign requested address" "$ERR"; then why="the host is reachable only over IPv6, which GitHub runners lack (the Direct connection string); use the Session pooler string"
  elif grep -qiE "timed out|timeout expired" "$ERR"; then why="the connection timed out"
  elif grep -qi "Connection refused" "$ERR"; then why="the server refused the connection (check the port: 5432 for the Session pooler)"
  elif grep -qiE "invalid (URI|connection option|integer value|port)|missing \"=\"|unterminated quoted" "$ERR"; then why="the string is not a valid connection string (no quotes, no [YOUR-PASSWORD] placeholder)"
  elif grep -qiE "could not connect|connection to server" "$ERR"; then why="the server could not be reached"
  fi
  if [[ -n "$why" ]]; then
    echo "  $where: could not connect: $why. Check the ${2} secret (use Supabase's Session pooler string)."
  else
    local code; code="$(grep -oE 'ERROR: +[A-Z][A-Z0-9_]{2,47}' "$ERR" | head -1 | awk '{print $2}')"
    echo "  $where: failed${code:+ ($code)}"
  fi
}

central() { "${PSQL[@]}" "$OMNISPACE_CENTRAL_DSN" "$@" 2>"$ERR"; }
warehouse() { "${PSQL[@]}" "$OMNISPACE_WAREHOUSE_DSN" "$@" 2>"$ERR"; }

# Close a batch the bridge left running after a failure, so the next run can open a new one.
fail_open_batch() {
  central -v ssk="$1" -v entity="$2" <<'SQL' >/dev/null || true
begin; set local role omnispace_worker;
select integration.finish_batch(batch_id, 'BRIDGE_LOAD_ERROR', false) from integration.sync_batch
 where source_system_key = :ssk and entity = :'entity' and status = 'running';
commit;
SQL
}

overall=0
for org in $ORGS; do
  [[ "$org" =~ ^[A-Z]{2,10}$ ]] || { echo "$org: not an organization code"; overall=1; continue; }
  echo "$org"
  ids="$(central -v org="$org" <<'SQL'
select o.org_key || ' ' || s.source_system_key from org.organization o join org.source_system s using (org_key)
 where o.org_code = :'org' and o.registry_status in ('approved','provisional');
SQL
)" || { explain "$org" OMNISPACE_CENTRAL_DSN; overall=1; continue; }
  if [[ ! "$ids" =~ ^[0-9]+\ [0-9]+$ ]]; then
    echo "  not registered in the central database (or more than one source system): skipped"; overall=1; continue
  fi
  read -r org_key ssk <<<"$ids"

  org_ok=1
  for entity in $ENTITIES; do
    # Where the bridge stopped reading the warehouse last time (kept with its own sync_log lines).
    marker="$(central -v org_key="$org_key" -v entity="$entity" <<'SQL'
select coalesce(max(details ->> 'wh_loaded_until'), '') from integration.sync_log
 where org_key = :org_key and details ->> 'source' = 'warehouse_bridge' and details ->> 'entity' = :'entity';
SQL
)" || { explain "$entity" OMNISPACE_CENTRAL_DSN; org_ok=0; break; }
    run_type=incremental; [ -z "$marker" ] && { run_type=backfill; marker='-infinity'; }
    [[ "$RELOAD" == *" $org:$entity "* ]] && { run_type=backfill; marker='-infinity'; echo "  $entity: reading again from the start"; }

    # Stream what the warehouse stored since then into the central loader. The organization comes from the command
    # line and the central registry, never from a record.
    out="$(set -o pipefail
      warehouse -v org="$org" -v marker="$marker" -v tbl="${TABLE[$entity]}" <<'SQL' \
        | "${PSQL[@]}" "$OMNISPACE_CENTRAL_DSN" -v org_key="$org_key" -v ssk="$ssk" -v entity="$entity" \
            -v run_type="$run_type" -v page_size="$PAGE_SIZE" -f "$HERE/load_entity.sql" 2>>"$ERR"
copy (select record::text, to_char(loaded_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')
        from omnispace_wh.:"tbl" where org_code = :'org' and loaded_at > :'marker'::timestamptz
       order by source_updated_at)
  to stdout with (format csv, quote e'\x01', delimiter e'\x02');
SQL
    )" || { explain "$entity" "OMNISPACE_WAREHOUSE_DSN or OMNISPACE_CENTRAL_DSN"; fail_open_batch "$ssk" "$entity"; org_ok=0; break; }
    echo "  $out"
  done

  # Refresh the reporting summaries for the dates that changed, then record the connection's status.
  if (( org_ok )); then
    central -v org_key="$org_key" <<'SQL' >/dev/null || { explain "refresh" OMNISPACE_CENTRAL_DSN; org_ok=0; }
begin; set local role omnispace_worker;
select reporting.refresh_changed();
select integration.finish_run(:org_key::smallint, true, null, false);
commit;
SQL
  fi
  if (( ! org_ok )); then
    overall=1
    central -v org_key="$org_key" <<'SQL' >/dev/null || true
begin; set local role omnispace_worker;
select reporting.refresh_changed();
select integration.finish_run(:org_key::smallint, false, 'BRIDGE_LOAD_ERROR', false);
commit;
SQL
    echo "  $org: failed"
  else
    echo "  $org: ok"
  fi
done

# Re-evaluate the decision rules on the refreshed data (migration 42). Skipped quietly on a database that does not have
# the decision layer yet; a failure here never fails the copy, because the data itself is already loaded.
central <<'SQL' >/dev/null 2>>"$ERR" || echo "  insights: not evaluated (see the log above)"
begin; set local role omnispace_worker;
do $$ begin
  if to_regprocedure('decision.evaluate()') is not null then execute 'select decision.evaluate()'; end if;
end $$;
commit;
SQL
exit $overall
