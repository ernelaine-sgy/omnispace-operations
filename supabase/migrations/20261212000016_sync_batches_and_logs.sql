-- Milestone 3 / migration 16: synchronization batches and logs. Independent of D3 (how the worker reaches a source)
-- and of staging/fact grain: a batch records ONE run for ONE entity endpoint of ONE source system, using the contract
-- v1.3 request shape (updated_since, after_key, fixed updated_until boundary) and the composite cursor (updated_at, key).

-- Entity names are the contract v1.3 envelope enum, verbatim.
create function integration.is_contract_entity(p text) returns boolean
language sql immutable set search_path = '' as $$
  select p in ('order_lines','returns','products','inventory_snapshots','expenses','targets','control_totals') $$;
revoke all on function integration.is_contract_entity(text) from public, anon, authenticated;
grant execute on function integration.is_contract_entity(text) to omnispace_worker;   -- evaluated inside CHECK constraints on insert

create function integration.block_mutation() returns trigger language plpgsql set search_path = '' as $$
begin raise exception '%.% is append-only (% blocked)', tg_table_schema, tg_table_name, tg_op using errcode = 'raise_exception'; end $$;
revoke all on function integration.block_mutation() from public, anon, authenticated;

create table integration.sync_batch (
  batch_id              uuid primary key default gen_random_uuid(),
  org_key               smallint not null references org.organization (org_key) on delete restrict,
  source_system_key     smallint not null references org.source_system (source_system_key) on delete restrict,
  entity                text not null check (integration.is_contract_entity(entity)),
  run_type              text not null check (run_type in ('backfill','incremental','manual','retry','replay')),
  status                text not null default 'queued'
                          check (status in ('queued','running','succeeded','partial','failed','cancelled')),
  idempotency_key       text unique check (length(idempotency_key) between 8 and 200),
  retry_of              uuid references integration.sync_batch (batch_id) on delete restrict,
  requested_by          uuid,                         -- profile id for manual/admin runs; NULL for scheduled. No FK: history outlives users
  -- Request window (contract v1.3 request object). updated_until is fixed for the whole run.
  updated_since         timestamptz not null,
  after_key             text collate "C" check (after_key is null or length(after_key) between 1 and 64),
  updated_until         timestamptz not null,
  -- Last cursor actually received; NULL when the run returned no rows.
  cursor_end_updated_at timestamptz,
  cursor_end_key        text collate "C" check (cursor_end_key is null or length(cursor_end_key) between 1 and 64),
  records_received      integer not null default 0 check (records_received  >= 0),
  records_accepted      integer not null default 0 check (records_accepted  >= 0),
  records_rejected      integer not null default 0 check (records_rejected  >= 0),
  records_processed     integer not null default 0 check (records_processed >= 0),
  failure_code          text check (failure_code ~ '^[A-Z][A-Z0-9_]{2,47}$'),  -- short code only; detail goes to sync_log
  queued_at             timestamptz not null default now(),
  started_at            timestamptz,
  finished_at           timestamptz,
  constraint sync_batch_window        check (updated_until > updated_since),
  constraint sync_batch_cursor_pair   check ((cursor_end_updated_at is null) = (cursor_end_key is null)),
  constraint sync_batch_cursor_bounds check (cursor_end_updated_at is null
                                             or (cursor_end_updated_at >= updated_since and cursor_end_updated_at <= updated_until)),
  constraint sync_batch_counts        check (records_accepted + records_rejected <= records_received
                                             and records_processed <= records_accepted),
  constraint sync_batch_retry_link    check ((run_type = 'retry') = (retry_of is not null)),
  constraint sync_batch_lifecycle     check (
       (status = 'queued'    and started_at is null and finished_at is null)
    or (status = 'running'   and started_at is not null and finished_at is null)
    or (status = 'cancelled' and finished_at is not null)
    or (status in ('succeeded','partial','failed') and started_at is not null and finished_at is not null)),
  constraint sync_batch_time_order    check (finished_at is null or started_at is null or finished_at >= started_at),
  constraint sync_batch_outcome       check (
       (status <> 'succeeded' or (records_rejected = 0 and failure_code is null and records_accepted + records_rejected = records_received))
    and (status <> 'partial'   or (records_rejected > 0 and records_accepted + records_rejected = records_received))
    and (status <> 'failed'    or failure_code is not null))
);
comment on table integration.sync_batch is
  'One run of one contract entity for one source system. Status moves queued -> running -> succeeded|partial|failed, '
  'or queued|running -> cancelled; terminal rows are immutable (trigger). At most one queued/running batch per source+entity.';

-- Overlapping runs for the same source+entity would race on the checkpoint, so they are impossible.
create unique index sync_batch_one_active_idx on integration.sync_batch (source_system_key, entity)
  where status in ('queued','running');
create index sync_batch_org_entity_time_idx on integration.sync_batch (org_key, entity, queued_at desc);
create index sync_batch_source_idx          on integration.sync_batch (source_system_key);
create index sync_batch_retry_of_idx        on integration.sync_batch (retry_of) where retry_of is not null;

-- The source system must belong to the batch's organization.
-- SECURITY DEFINER: an integrity check must see every row, whatever the caller's RLS visibility.
create function integration.sync_batch_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    if not exists (select 1 from org.source_system s where s.source_system_key = new.source_system_key and s.org_key = new.org_key) then
      raise exception 'SOURCE_ORG_MISMATCH: source system % does not belong to organization %', new.source_system_key, new.org_key
        using errcode = 'check_violation';
    end if;
    if new.status <> 'queued' then
      raise exception 'BATCH_MUST_START_QUEUED' using errcode = 'check_violation';
    end if;
    return new;
  end if;
  -- UPDATE
  if old.status in ('succeeded','partial','failed','cancelled') then
    raise exception 'BATCH_IMMUTABLE: batch % is % and cannot change', old.batch_id, old.status using errcode = 'check_violation';
  end if;
  if (new.org_key, new.source_system_key, new.entity, new.run_type, new.idempotency_key, new.retry_of, new.requested_by,
      new.updated_since, new.after_key, new.updated_until, new.queued_at)
     is distinct from
     (old.org_key, old.source_system_key, old.entity, old.run_type, old.idempotency_key, old.retry_of, old.requested_by,
      old.updated_since, old.after_key, old.updated_until, old.queued_at) then
    raise exception 'BATCH_IDENTITY_IMMUTABLE: the request window and identity of a batch cannot change' using errcode = 'check_violation';
  end if;
  if new.status is distinct from old.status and not (
       (old.status = 'queued'  and new.status in ('running','cancelled'))
    or (old.status = 'running' and new.status in ('succeeded','partial','failed','cancelled'))) then
    raise exception 'BATCH_BAD_TRANSITION: % -> %', old.status, new.status using errcode = 'check_violation';
  end if;
  return new;
end $$;
revoke all on function integration.sync_batch_guard() from public, anon, authenticated;
create trigger trg_sync_batch_guard before insert or update on integration.sync_batch
  for each row execute function integration.sync_batch_guard();
create trigger trg_sync_batch_no_delete before delete or truncate on integration.sync_batch
  for each statement execute function integration.block_mutation();

-- Append-only operational log. Never put secrets or customer data in it (top-level keys are checked as a guard).
create table integration.sync_log (
  log_id     bigint generated always as identity primary key,
  batch_id   uuid references integration.sync_batch (batch_id) on delete restrict,
  org_key    smallint not null references org.organization (org_key) on delete restrict,
  logged_at  timestamptz not null default now(),
  level      text not null check (level in ('debug','info','warning','error')),
  event      text not null check (event ~ '^[a-z][a-z0-9_.]{2,63}$'),
  message    text check (length(message) <= 2000),
  details    jsonb not null default '{}'::jsonb check (jsonb_typeof(details) = 'object'),
  constraint sync_log_no_secret_keys check (not (details ?| array['password','secret','token','access_token','refresh_token',
                                                                  'api_key','apikey','authorization','service_role_key']))
);
create index sync_log_batch_idx    on integration.sync_log (batch_id, logged_at) where batch_id is not null;
create index sync_log_org_time_idx on integration.sync_log (org_key, logged_at desc);
create index sync_log_errors_idx   on integration.sync_log (logged_at desc) where level = 'error';

-- A log line about a batch must name the batch's organization.
-- SECURITY DEFINER: an integrity check must see every row, whatever the caller's RLS visibility.
create function integration.sync_log_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.batch_id is not null and not exists
     (select 1 from integration.sync_batch b where b.batch_id = new.batch_id and b.org_key = new.org_key) then
    raise exception 'LOG_ORG_MISMATCH' using errcode = 'check_violation';
  end if;
  return new;
end $$;
revoke all on function integration.sync_log_guard() from public, anon, authenticated;
create trigger trg_sync_log_guard before insert on integration.sync_log
  for each row execute function integration.sync_log_guard();
create trigger trg_sync_log_append_only before update or delete or truncate on integration.sync_log
  for each statement execute function integration.block_mutation();

alter table integration.sync_batch enable row level security;
alter table integration.sync_log   enable row level security;

-- Worker (NOLOGIN until D3/D4): create batches, move them through the lifecycle, write logs. Identity columns are
-- not updatable at all (column grants), and the trigger enforces transitions for every caller, owner included.
grant select, insert on integration.sync_batch to omnispace_worker;
grant update (status, started_at, finished_at, cursor_end_updated_at, cursor_end_key, records_received, records_accepted,
              records_rejected, records_processed, failure_code) on integration.sync_batch to omnispace_worker;
grant select, insert on integration.sync_log to omnispace_worker;
