-- Milestone 3 / migration 17: per source system + entity checkpoint holding the contract v1.3 composite cursor
-- (updated_at, key). This is the "integration.entity_cursor" table proposed as D5, built under the name sync_checkpoint
-- on the owner's instruction of 2026-12-13. No row = never synced (the next run is a backfill).
create table integration.sync_checkpoint (
  source_system_key smallint not null references org.source_system (source_system_key) on delete restrict,
  entity            text not null check (integration.is_contract_entity(entity)),
  org_key           smallint not null references org.organization (org_key) on delete restrict,
  cursor_updated_at timestamptz not null,
  cursor_key        text collate "C" not null check (length(cursor_key) between 1 and 64),
  last_batch_id     uuid not null references integration.sync_batch (batch_id) on delete restrict,
  last_success_at   timestamptz not null,
  updated_at        timestamptz not null default now(),
  primary key (source_system_key, entity)
);
create index sync_checkpoint_org_idx        on integration.sync_checkpoint (org_key);
create index sync_checkpoint_last_batch_idx on integration.sync_checkpoint (last_batch_id);
alter table integration.sync_checkpoint enable row level security;

-- The ONLY way a checkpoint moves. Rules:
--   * the batch must be succeeded or partial (partial = rejected rows are already in quarantine, so nothing is lost)
--   * the cursor never moves backwards; re-running with the same batch, or a batch at the same cursor, is a no-op
--   * a batch with no rows leaves the cursor where it is and only refreshes last_success_at (freshness)
-- Returns 'advanced', 'unchanged' or 'refreshed'. Safe to call repeatedly.
create function integration.advance_checkpoint(p_batch_id uuid) returns text
language plpgsql security definer set search_path = '' as $$
declare b integration.sync_batch; c integration.sync_checkpoint;
begin
  select * into b from integration.sync_batch where batch_id = p_batch_id;
  if not found then raise exception 'BATCH_NOT_FOUND' using errcode = 'PT404'; end if;
  if b.status not in ('succeeded','partial') then
    raise exception 'BATCH_NOT_SUCCESSFUL: batch % is %', b.batch_id, b.status using errcode = 'check_violation';
  end if;

  select * into c from integration.sync_checkpoint
   where source_system_key = b.source_system_key and entity = b.entity for update;

  if b.cursor_end_updated_at is null then                       -- the run returned no rows
    if found then
      if c.last_batch_id = b.batch_id then return 'unchanged'; end if;
      update integration.sync_checkpoint set last_batch_id = b.batch_id, last_success_at = b.finished_at, updated_at = now()
       where source_system_key = b.source_system_key and entity = b.entity and last_success_at < b.finished_at;
      return case when found then 'refreshed' else 'unchanged' end;
    end if;
    return 'unchanged';                                         -- never synced and nothing received: nothing to record
  end if;

  if not found then
    insert into integration.sync_checkpoint (source_system_key, entity, org_key, cursor_updated_at, cursor_key, last_batch_id, last_success_at)
    values (b.source_system_key, b.entity, b.org_key, b.cursor_end_updated_at, b.cursor_end_key, b.batch_id, b.finished_at);
    return 'advanced';
  end if;

  -- Byte-wise key order (collate "C"), exactly as both approved adapters order their pages.
  if (b.cursor_end_updated_at, b.cursor_end_key collate "C") < (c.cursor_updated_at, c.cursor_key collate "C") then
    raise exception 'CURSOR_REGRESSION: batch cursor (%, %) is behind checkpoint (%, %)',
      b.cursor_end_updated_at, b.cursor_end_key, c.cursor_updated_at, c.cursor_key using errcode = 'check_violation';
  end if;
  if (b.cursor_end_updated_at, b.cursor_end_key) = (c.cursor_updated_at, c.cursor_key) then
    return 'unchanged';
  end if;
  update integration.sync_checkpoint
     set cursor_updated_at = b.cursor_end_updated_at, cursor_key = b.cursor_end_key,
         last_batch_id = b.batch_id, last_success_at = greatest(c.last_success_at, b.finished_at), updated_at = now()
   where source_system_key = b.source_system_key and entity = b.entity;
  return 'advanced';
end $$;
revoke all on function integration.advance_checkpoint(uuid) from public, anon, authenticated;
grant execute on function integration.advance_checkpoint(uuid) to omnispace_worker;

-- Worker reads checkpoints to build the next request; it cannot write them directly.
grant select on integration.sync_checkpoint to omnispace_worker;
