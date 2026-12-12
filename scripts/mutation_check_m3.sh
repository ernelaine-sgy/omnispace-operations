#!/usr/bin/env bash
# Each deliberate break must make supabase/tests/m3_sync.sql FAIL. Uses the disposable test database only
# (run scripts/run_local_tests.sh first). Exits non-zero if any break goes unnoticed.
cd "$(dirname "$0")/.."
D="psql -d omnispace_central_test -v ON_ERROR_STOP=1 -qAt"
caught=0; total=0
check(){ out=$($D -f supabase/tests/m3_sync.sql 2>&1); total=$((total+1))
  if echo "$out" | grep -q "M3 TESTS FAILED"; then caught=$((caught+1)); echo "CAUGHT: $1  ->  $(echo "$out" | grep -o 'failed: .*' | cut -c1-140)"; else echo "MISSED: $1"; fi; }
mut(){ $D -c "$2" >/dev/null 2>&1 || echo "  (mutation SQL failed for: $1)"; check "$1"; $D -c "$3" >/dev/null 2>&1 || echo "  (restore failed for: $1)"; }
fmut(){ fn="$2"; orig=$($D -c "select pg_get_functiondef('$fn'::regprocedure)"); mod="${orig//"$3"/"$4"}"
  [ "$orig" = "$mod" ] && echo "  (substring not found for: $1)"
  echo "$mod" | $D -f - >/dev/null 2>&1; check "$1"; echo "$orig" | $D -f - >/dev/null 2>&1; }

mut "finished batches become editable (guard trigger dropped)" \
  "drop trigger trg_sync_batch_guard on integration.sync_batch" \
  "create trigger trg_sync_batch_guard before insert or update on integration.sync_batch for each row execute function integration.sync_batch_guard()"
mut "sync log readable by every active user" \
  "drop policy sync_log_select on integration.sync_log; create policy sync_log_select on integration.sync_log for select to authenticated using ((select app.is_active()))" \
  "drop policy sync_log_select on integration.sync_log; create policy sync_log_select on integration.sync_log for select to authenticated using ((select app.has_role('super_admin')))"
mut "worker may write checkpoints directly" \
  "grant insert, update on integration.sync_checkpoint to omnispace_worker" \
  "revoke insert, update on integration.sync_checkpoint from omnispace_worker"
mut "overlapping batches allowed (one-active index dropped)" \
  "drop index integration.sync_batch_one_active_idx" \
  "create unique index sync_batch_one_active_idx on integration.sync_batch (source_system_key, entity) where status in ('queued','running')"
mut "secret-looking log keys allowed" \
  "alter table integration.sync_log drop constraint sync_log_no_secret_keys" \
  "alter table integration.sync_log add constraint sync_log_no_secret_keys check (not (details ?| array['password','secret','token','access_token','refresh_token','api_key','apikey','authorization','service_role_key']))"
mut "quarantined records deletable" \
  "drop trigger trg_quarantine_no_delete on integration.quarantine_record" \
  "create trigger trg_quarantine_no_delete before delete or truncate on integration.quarantine_record for each statement execute function integration.block_mutation()"
mut "pending-org guard removed from capability snapshots" \
  "drop trigger trg_forbid_pending_org on org.org_capability" \
  "create trigger trg_forbid_pending_org before insert or update of org_key on org.org_capability for each row execute function org.forbid_pending_org()"
fmut "checkpoint may move backwards"   "integration.advance_checkpoint(uuid)" "raise exception 'CURSOR_REGRESSION" "return 'advanced'; raise exception 'CURSOR_REGRESSION"
fmut "quarantine evidence editable (payload/reasons no longer compared)" "integration.quarantine_guard()" "old.payload, old.reasons" "new.payload, new.reasons"
fmut "quarantine review without admin gate" "api.admin_review_quarantine(bigint,text,text)" "perform app.admin_gate();" "perform 1;"
echo; echo "mutations caught: $caught / $total"; [ "$caught" = "$total" ]
