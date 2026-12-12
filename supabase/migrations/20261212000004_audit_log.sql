-- Milestone 1 / migration 4: append-only audit log.
create table audit.audit_log (
  id          bigint generated always as identity primary key,
  occurred_at timestamptz not null default now(),
  actor_id    uuid,                                   -- no FK: the log must outlive users
  actor_type  text not null default 'system' check (actor_type in ('user','system','worker')),
  org_key     smallint,                               -- FK added in the org registry migration
  action      text not null check (length(action) > 0),
  entity      text,
  entity_id   text,
  result      text not null default 'success' check (result in ('success','warning','failed')),
  details     jsonb not null default '{}'::jsonb,
  request_id  text
);
comment on table audit.audit_log is 'Append-only. UPDATE, DELETE and TRUNCATE are blocked by privileges AND by triggers.';
create index audit_log_occurred_at_idx on audit.audit_log (occurred_at);
create index audit_log_org_time_idx    on audit.audit_log (org_key, occurred_at);
create index audit_log_action_idx      on audit.audit_log (action);
alter table audit.audit_log enable row level security;

create function audit.block_mutation() returns trigger language plpgsql set search_path = '' as $$
begin raise exception 'audit_log is append-only (% blocked)', tg_op using errcode = 'raise_exception'; end $$;

-- Statement-level triggers fire even when zero rows match, so the block cannot be bypassed by a WHERE clause.
create trigger trg_block_update_delete before update or delete on audit.audit_log
  for each statement execute function audit.block_mutation();
create trigger trg_block_truncate before truncate on audit.audit_log
  for each statement execute function audit.block_mutation();

revoke all on audit.audit_log from public, anon, authenticated, omnispace_worker;

-- The only write path. Callable by the worker and by (future) SECURITY DEFINER admin RPCs.
create function audit.write_event(
  p_action text, p_entity text default null, p_entity_id text default null,
  p_org_key smallint default null, p_result text default 'success',
  p_details jsonb default '{}'::jsonb, p_actor_type text default null, p_request_id text default null
) returns bigint language plpgsql security definer set search_path = '' as $$
declare v_actor uuid := auth.uid(); v_id bigint;
begin
  insert into audit.audit_log (actor_id, actor_type, org_key, action, entity, entity_id, result, details, request_id)
  values (v_actor, coalesce(p_actor_type, case when v_actor is null then 'system' else 'user' end),
          p_org_key, p_action, p_entity, p_entity_id, p_result, coalesce(p_details, '{}'::jsonb), p_request_id)
  returning id into v_id;
  return v_id;
end $$;

revoke all on function audit.block_mutation() from public, anon, authenticated;
revoke all on function audit.write_event(text,text,text,smallint,text,jsonb,text,text) from public, anon, authenticated;
grant execute on function audit.write_event(text,text,text,smallint,text,jsonb,text,text) to omnispace_worker;
