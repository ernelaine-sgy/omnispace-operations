-- Milestone 3 / migration 18: quarantine for records the worker rejected. Generic on purpose: it stores the record as
-- the adapter delivered it (contract v1.3 shape, which carries no customer names, e-mails or phones) plus the reasons,
-- so it does NOT depend on staging or fact-table grain (D1, D2, D10 stay open). Nothing is ever silently dropped:
-- rows cannot be deleted, and closing one requires a named reviewer and a written note.
create table integration.quarantine_record (
  quarantine_id      bigint generated always as identity primary key,
  batch_id           uuid not null references integration.sync_batch (batch_id) on delete restrict,
  org_key            smallint not null references org.organization (org_key) on delete restrict,
  entity             text not null check (integration.is_contract_entity(entity)),
  source_record_key  text collate "C" check (source_record_key is null or length(source_record_key) between 1 and 64), -- NULL when the record had no usable key
  payload            jsonb not null,
  reasons            jsonb not null check (jsonb_typeof(reasons) = 'array' and jsonb_array_length(reasons) > 0),
  status             text not null default 'open'
                       check (status in ('open','replay_requested','replayed','discarded','resolved')),
  received_at        timestamptz not null default now(),
  reviewed_by        uuid,                -- profile id; no FK so history outlives users
  reviewed_at        timestamptz,
  review_note        text check (review_note is null or length(btrim(review_note)) between 3 and 2000),
  replayed_in_batch  uuid references integration.sync_batch (batch_id) on delete restrict,
  constraint quarantine_review_fields check (
       (status = 'open'               and reviewed_by is null and reviewed_at is null and replayed_in_batch is null)
    or (status = 'replay_requested'   and reviewed_by is not null and reviewed_at is not null and replayed_in_batch is null)
    or (status in ('discarded','resolved') and reviewed_by is not null and reviewed_at is not null and review_note is not null)
    or (status = 'replayed'           and replayed_in_batch is not null))
);
-- The same record is quarantined at most once per batch (a worker retrying a page cannot duplicate it).
create unique index quarantine_once_per_batch_idx on integration.quarantine_record (batch_id, entity, source_record_key)
  where source_record_key is not null;
create index quarantine_open_idx   on integration.quarantine_record (org_key, entity, received_at) where status in ('open','replay_requested');
create index quarantine_batch_idx  on integration.quarantine_record (batch_id);
create index quarantine_replay_idx on integration.quarantine_record (replayed_in_batch) where replayed_in_batch is not null;

-- SECURITY DEFINER: an integrity check must see every row, whatever the caller's RLS visibility.
create function integration.quarantine_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    if new.status <> 'open' then raise exception 'QUARANTINE_MUST_START_OPEN' using errcode = 'check_violation'; end if;
    if not exists (select 1 from integration.sync_batch b
                    where b.batch_id = new.batch_id and b.org_key = new.org_key and b.entity = new.entity) then
      raise exception 'QUARANTINE_BATCH_MISMATCH: batch, organization and entity must agree' using errcode = 'check_violation';
    end if;
    return new;
  end if;
  if (new.batch_id, new.org_key, new.entity, new.source_record_key, new.payload, new.reasons, new.received_at)
     is distinct from (old.batch_id, old.org_key, old.entity, old.source_record_key, old.payload, old.reasons, old.received_at) then
    raise exception 'QUARANTINE_EVIDENCE_IMMUTABLE: the stored record and reasons cannot change' using errcode = 'check_violation';
  end if;
  if new.status is distinct from old.status and not (
       (old.status = 'open'             and new.status in ('replay_requested','discarded','resolved'))
    or (old.status = 'replay_requested' and new.status in ('replayed','open'))) then
    raise exception 'QUARANTINE_BAD_TRANSITION: % -> %', old.status, new.status using errcode = 'check_violation';
  end if;
  if new.status = 'replayed' and not exists (select 1 from integration.sync_batch b
       where b.batch_id = new.replayed_in_batch and b.run_type = 'replay' and b.org_key = new.org_key and b.entity = new.entity) then
    raise exception 'QUARANTINE_REPLAY_BATCH_INVALID: must be a replay batch for the same organization and entity' using errcode = 'check_violation';
  end if;
  return new;
end $$;
revoke all on function integration.quarantine_guard() from public, anon, authenticated;
create trigger trg_quarantine_guard before insert or update on integration.quarantine_record
  for each row execute function integration.quarantine_guard();
create trigger trg_quarantine_no_delete before delete or truncate on integration.quarantine_record
  for each statement execute function integration.block_mutation();
alter table integration.quarantine_record enable row level security;

-- Worker: add records, and mark a replay-requested record as replayed. Review decisions belong to Super Admins (api RPC).
grant select, insert on integration.quarantine_record to omnispace_worker;
grant update (status, replayed_in_batch) on integration.quarantine_record to omnispace_worker;
