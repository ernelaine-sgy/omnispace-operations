-- Phase 6 / migration 46: Masked quarantine view, idempotent CSV import RPC, and replay-without-duplicates.

create or replace function integration.mask_sensitive_json(p jsonb) returns jsonb
language sql immutable set search_path = '' as $$
  select case
    when p is null or jsonb_typeof(p) <> 'object' then p
    else (
      select coalesce(jsonb_object_agg(
        k,
        case
          when k ~* '(email|phone|mobile|address|customer_name|password|secret|token|api_key|publishable_key)' then '"***"'::jsonb
          else v
        end
      ), '{}'::jsonb)
      from jsonb_each(p) as kv(k, v)
    )
  end
$$;

create or replace view api.v_quarantine_masked with (security_invoker = true) as
  select q.quarantine_id, q.batch_id, q.org_key, o.org_code, q.entity, q.source_record_key,
         integration.mask_sensitive_json(q.payload) as payload,
         q.reasons, q.status, q.received_at, q.reviewed_by, q.reviewed_at, q.review_note, q.replayed_in_batch
    from integration.quarantine_record q
    join org.organization o on o.org_key = q.org_key;

grant select on api.v_quarantine_masked to authenticated;

-- Idempotent CSV import for Super Admin (aal2). Uses p_idempotency_key on integration.sync_batch
-- so re-uploading the exact same CSV file never duplicates facts.
create or replace function api.admin_import_csv_rows(
  p_org_code text,
  p_entity text,
  p_rows jsonb,
  p_idempotency_key text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_org smallint;
  v_sys smallint;
  v_existing uuid;
  v_batch uuid;
  v_res jsonb;
begin
  perform app.admin_gate();
  if p_entity not in ('products','order_lines','returns','expenses','targets','inventory_snapshots') then
    raise exception 'INVALID_ENTITY' using errcode = 'PT400';
  end if;
  if p_rows is null or jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then
    raise exception 'EMPTY_ROWS' using errcode = 'PT400';
  end if;
  if p_idempotency_key is null or length(btrim(p_idempotency_key)) < 8 then
    raise exception 'IDEMPOTENCY_KEY_REQUIRED' using errcode = 'PT400';
  end if;

  select org_key into v_org from org.organization where org_code = upper(btrim(p_org_code));
  if v_org is null then raise exception 'ORG_NOT_FOUND' using errcode = 'PT404'; end if;

  select source_system_key into v_sys from org.source_system where org_key = v_org order by source_system_key limit 1;
  if v_sys is null then raise exception 'SOURCE_SYSTEM_NOT_FOUND' using errcode = 'PT404'; end if;

  select batch_id into v_existing
    from integration.sync_batch
   where source_system_key = v_sys and entity = p_entity and idempotency_key = btrim(p_idempotency_key)
     and status in ('succeeded', 'partial');
  if v_existing is not null then
    return jsonb_build_object('duplicate', true, 'batch_id', v_existing);
  end if;

  insert into integration.sync_batch (org_key, source_system_key, entity, run_type, status, updated_since, updated_until, idempotency_key)
  values (v_org, v_sys, p_entity, 'manual', 'running', now() - interval '365 days', now(), btrim(p_idempotency_key))
  returning batch_id into v_batch;

  v_res := integration.load_page(v_batch, p_rows);

  update integration.sync_batch
     set status = case when coalesce((v_res ->> 'rejected')::int, 0) > 0 then 'partial' else 'succeeded' end,
         finished_at = now(),
         rows_fetched = jsonb_array_length(p_rows),
         rows_loaded = coalesce((v_res ->> 'loaded')::int, 0),
         rows_rejected = coalesce((v_res ->> 'rejected')::int, 0)
   where batch_id = v_batch;

  perform reporting.refresh_changed();
  perform audit.write_event('integration.csv_imported', 'integration.sync_batch', v_batch::text, v_org, 'success',
                            jsonb_build_object('entity', p_entity, 'rows', jsonb_array_length(p_rows)));

  return jsonb_build_object('duplicate', false, 'batch_id', v_batch, 'result', v_res);
end $$;

revoke all on function api.admin_import_csv_rows(text, text, jsonb, text) from public, anon;
grant execute on function api.admin_import_csv_rows(text, text, jsonb, text) to authenticated;
