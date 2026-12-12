-- Milestone 3 / migration 19: who may see synchronization data, and the API surface for it.
--   Active users (Executive, Super Admin): source systems, batch status/counters, checkpoint freshness.
--     (Batches carry only a short failure_code; error detail lives in sync_log.)
--   Super Admin only: sync_log (operational detail) and quarantine_record (stored records and reasons).
--   Writes: worker grants (migrations 15-18) and one audited, MFA-gated Super Admin RPC for quarantine review.
--   Not here (depend on D3/D4): triggering a sync, retry/replay execution, backfill, connection configuration.
grant usage on schema integration to authenticated;

-- The worker role is subject to RLS (never BYPASSRLS), so without policies it would see no rows at all, including the
-- org tables it was granted in Milestone 1. Each policy is TO omnispace_worker only; what it may actually do is still
-- limited by its table and column grants (no DELETE anywhere, checkpoints only via advance_checkpoint).
create policy worker_access on org.organization            for all to omnispace_worker using (true) with check (true);
create policy worker_access on org.org_connection          for all to omnispace_worker using (true) with check (true);
create policy worker_access on org.org_capability          for all to omnispace_worker using (true) with check (true);
create policy worker_access on org.connection_check        for all to omnispace_worker using (true) with check (true);
create policy worker_access on org.source_system           for all to omnispace_worker using (true) with check (true);
create policy worker_access on integration.sync_batch      for all to omnispace_worker using (true) with check (true);
create policy worker_access on integration.sync_log        for all to omnispace_worker using (true) with check (true);
create policy worker_access on integration.sync_checkpoint for all to omnispace_worker using (true) with check (true);
create policy worker_access on integration.quarantine_record for all to omnispace_worker using (true) with check (true);

grant select on org.source_system, integration.sync_batch, integration.sync_checkpoint,
                integration.sync_log, integration.quarantine_record to authenticated;

create policy source_system_select   on org.source_system           for select to authenticated using ((select app.is_active()));
create policy sync_batch_select      on integration.sync_batch      for select to authenticated using ((select app.is_active()));
create policy sync_checkpoint_select on integration.sync_checkpoint for select to authenticated using ((select app.is_active()));
create policy sync_log_select        on integration.sync_log        for select to authenticated using ((select app.has_role('super_admin')));
create policy quarantine_select      on integration.quarantine_record for select to authenticated using ((select app.has_role('super_admin')));

create view api.v_source_systems with (security_invoker = true) as
  select s.source_system_key, s.org_key, o.org_code, s.system_code, s.system_name, s.contract_version,
         s.approval_status, s.is_active
  from org.source_system s join org.organization o on o.org_key = s.org_key;

create view api.v_sync_batches with (security_invoker = true) as
  select b.batch_id, b.org_key, o.org_code, s.system_code, b.entity, b.run_type, b.status, b.retry_of,
         b.updated_since, b.updated_until, b.records_received, b.records_accepted, b.records_rejected,
         b.records_processed, b.failure_code, b.queued_at, b.started_at, b.finished_at
  from integration.sync_batch b
  join org.organization o on o.org_key = b.org_key
  join org.source_system s on s.source_system_key = b.source_system_key;

create view api.v_sync_checkpoints with (security_invoker = true) as
  select c.org_key, o.org_code, s.system_code, c.entity, c.cursor_updated_at, c.last_success_at, c.last_batch_id
  from integration.sync_checkpoint c
  join org.organization o on o.org_key = c.org_key
  join org.source_system s on s.source_system_key = c.source_system_key;

create view api.v_sync_log with (security_invoker = true) as
  select l.log_id, l.batch_id, l.org_key, o.org_code, l.logged_at, l.level, l.event, l.message, l.details
  from integration.sync_log l join org.organization o on o.org_key = l.org_key;

create view api.v_quarantine with (security_invoker = true) as
  select q.quarantine_id, q.batch_id, q.org_key, o.org_code, q.entity, q.source_record_key, q.payload, q.reasons,
         q.status, q.received_at, q.reviewed_by, q.reviewed_at, q.review_note, q.replayed_in_batch
  from integration.quarantine_record q join org.organization o on o.org_key = q.org_key;

grant select on api.v_source_systems, api.v_sync_batches, api.v_sync_checkpoints, api.v_sync_log, api.v_quarantine to authenticated;

-- Super Admin review of one quarantined record.
--   p_action: 'discard' | 'resolve' (both need a note), 'request_replay', 'cancel_replay' (back to open).
-- Idempotent: repeating the action that produced the current status is a no-op (returns false, writes nothing).
create function api.admin_review_quarantine(p_quarantine_id bigint, p_action text, p_note text default null)
returns boolean language plpgsql security definer set search_path = '' as $$
declare q integration.quarantine_record; v_target text;
begin
  perform app.admin_gate();
  v_target := case p_action when 'discard' then 'discarded' when 'resolve' then 'resolved'
                            when 'request_replay' then 'replay_requested' when 'cancel_replay' then 'open' end;
  if v_target is null then raise exception 'INVALID_ACTION' using errcode = 'PT400'; end if;
  if p_action in ('discard','resolve') and (p_note is null or length(btrim(p_note)) < 3) then
    raise exception 'NOTE_REQUIRED' using errcode = 'PT400';
  end if;

  select * into q from integration.quarantine_record where quarantine_id = p_quarantine_id for update;
  if not found then raise exception 'QUARANTINE_NOT_FOUND' using errcode = 'PT404'; end if;
  if q.status = v_target then return false; end if;
  if not ((q.status = 'open' and v_target in ('discarded','resolved','replay_requested'))
       or (q.status = 'replay_requested' and v_target = 'open')) then
    raise exception 'INVALID_TRANSITION' using errcode = 'PT409';
  end if;

  update integration.quarantine_record
     set status      = v_target,
         reviewed_by = case when v_target = 'open' then null else (select auth.uid()) end,
         reviewed_at = case when v_target = 'open' then null else now() end,
         review_note = coalesce(nullif(btrim(p_note), ''), review_note)
   where quarantine_id = p_quarantine_id;

  perform audit.write_event('quarantine.' || p_action, 'integration.quarantine_record', p_quarantine_id::text, q.org_key,
                            'success', jsonb_build_object('old', q.status, 'new', v_target));
  return true;
end $$;
revoke all on function api.admin_review_quarantine(bigint, text, text) from public, anon;
grant execute on function api.admin_review_quarantine(bigint, text, text) to authenticated;
