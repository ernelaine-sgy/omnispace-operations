-- ProGear PH (PSG) — Contract v1.4 Gateway Extension (Additive to 030_omnispace_sync_access.sql)
-- Target: Production ONLY (chirlzxkhscwfjhkwqug). NEVER install on Staging-v2 (wdhtqcsfprttjfidvyzq).
-- Preserves existing omnispace_sync.meta() and omnispace_sync.get_page() (v1.3) completely untouched.
-- Enforces the same omnispace_sync.allowed_user allowlist check and authenticated-only execution.

create or replace function omnispace_sync.get_v14_page(
  entity text,
  updated_since timestamptz default '1970-01-01T00:00:00Z',
  after_key text default null,
  updated_until timestamptz default null,
  "limit" int default 100
) returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_limit int := least(greatest(coalesce("limit", 100), 1), 1000);
  v_since timestamptz := coalesce(updated_since, '1970-01-01T00:00:00Z');
  v_until timestamptz := coalesce(updated_until, now());
  v_rows jsonb := '[]'::jsonb;
  v_last_ts timestamptz;
  v_last_key text;
begin
  if v_uid is null or not exists (
    select 1 from omnispace_sync.allowed_user where user_id = v_uid
  ) then
    raise exception 'FORBIDDEN' using errcode = '42501';
  end if;

  if entity = 'v14_product_variants' then
    select coalesce(jsonb_agg(row_to_json(t)), '[]'::jsonb),
           max(t.source_updated_at),
           (array_agg(t.source_variant_id order by t.source_updated_at desc, t.source_variant_id desc))[1]
      into v_rows, v_last_ts, v_last_key
      from (
        select *
          from omnispace_api.v14_product_variants v
         where v.source_updated_at <= v_until
           and (
             v.source_updated_at > v_since
             or (v.source_updated_at = v_since and after_key is not null and v.source_variant_id > after_key)
           )
         order by v.source_updated_at asc, v.source_variant_id asc
         limit v_limit
      ) t;

  elsif entity = 'v14_purchase_receipts' then
    select coalesce(jsonb_agg(row_to_json(t)), '[]'::jsonb),
           max(t.source_updated_at),
           (array_agg(t.source_receipt_item_id order by t.source_updated_at desc, t.source_receipt_item_id desc))[1]
      into v_rows, v_last_ts, v_last_key
      from (
        select *
          from omnispace_api.v14_purchase_receipts r
         where r.source_updated_at <= v_until
           and (
             r.source_updated_at > v_since
             or (r.source_updated_at = v_since and after_key is not null and r.source_receipt_item_id > after_key)
           )
         order by r.source_updated_at asc, r.source_receipt_item_id asc
         limit v_limit
      ) t;

  elsif entity = 'v14_inventory_movements' then
    select coalesce(jsonb_agg(row_to_json(t)), '[]'::jsonb),
           max(t.source_updated_at),
           (array_agg(t.source_movement_id order by t.source_updated_at desc, t.source_movement_id desc))[1]
      into v_rows, v_last_ts, v_last_key
      from (
        select *
          from omnispace_api.v14_inventory_movements m
         where m.source_updated_at <= v_until
           and (
             m.source_updated_at > v_since
             or (m.source_updated_at = v_since and after_key is not null and m.source_movement_id > after_key)
           )
         order by m.source_updated_at asc, m.source_movement_id asc
         limit v_limit
      ) t;

  elsif entity = 'v14_promotions' then
    v_rows := '[]'::jsonb;

  else
    raise exception 'UNKNOWN_V14_ENTITY: %', entity using errcode = 'PT400';
  end if;

  return jsonb_build_object(
    'entity', entity,
    'contract_version', '1.4',
    'count', jsonb_array_length(v_rows),
    'data', v_rows,
    'next_cursor', case when v_last_ts is not null
                        then jsonb_build_object('updated_since', v_last_ts, 'after_key', v_last_key)
                        else null end
  );
end $$;

revoke all on function omnispace_sync.get_v14_page(text, timestamptz, text, timestamptz, int) from public, anon;
grant execute on function omnispace_sync.get_v14_page(text, timestamptz, text, timestamptz, int) to authenticated;
