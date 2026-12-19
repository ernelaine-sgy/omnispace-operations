-- Real-time webhook inbox & idempotent ingestion function for store push events (omnispace_rt_*).

create table if not exists integration.webhook_inbox (
  inbox_id     bigint generated always as identity primary key,
  org_key      smallint not null references org.organization (org_key) on delete restrict,
  entity       text not null check (entity in ('products','order_lines','returns','expenses','targets','inventory_snapshots')),
  event_id     text not null check (length(btrim(event_id)) between 1 and 200),
  payload      jsonb not null,
  status       text not null default 'received' check (status in ('received','processed','failed')),
  error_detail text,
  received_at  timestamptz not null default now(),
  processed_at timestamptz,
  unique (org_key, entity, event_id)
);
create index if not exists webhook_inbox_org_idx on integration.webhook_inbox (org_key, received_at desc);

alter table integration.webhook_inbox enable row level security;
grant select on integration.webhook_inbox to authenticated;
grant insert, update, select on integration.webhook_inbox to omnispace_worker;

create policy webhook_inbox_admin_read on integration.webhook_inbox for select to authenticated
  using ((select app.has_role('super_admin')));

-- Idempotently records a pushed event, flags the org connection as immediately due for sync-runner,
-- and logs receipt without ever duplicating facts.
create or replace function integration.ingest_webhook_event(
  p_org_code text,
  p_entity text,
  p_event_id text,
  p_payload jsonb
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_org smallint;
  v_inbox_id bigint;
begin
  select org_key into v_org from org.organization where org_code = upper(btrim(p_org_code));
  if v_org is null then raise exception 'ORG_NOT_FOUND' using errcode = 'PT404'; end if;

  insert into integration.webhook_inbox (org_key, entity, event_id, payload)
  values (v_org, p_entity, btrim(p_event_id), coalesce(p_payload, '{}'::jsonb))
  on conflict (org_key, entity, event_id) do nothing
  returning inbox_id into v_inbox_id;

  if v_inbox_id is null then
    return jsonb_build_object('duplicate', true);
  end if;

  -- Mark connection immediately due so sync-runner pulls/reconciles the latest window on next run.
  update org.org_connection
     set sync_requested_at = now()
   where org_key = v_org and is_enabled;

  update integration.webhook_inbox
     set status = 'processed', processed_at = now()
   where inbox_id = v_inbox_id;

  return jsonb_build_object('duplicate', false, 'inbox_id', v_inbox_id, 'org_key', v_org);
end $$;

revoke all on function integration.ingest_webhook_event(text, text, text, jsonb) from public, anon, authenticated;
grant execute on function integration.ingest_webhook_event(text, text, text, jsonb) to omnispace_worker;
