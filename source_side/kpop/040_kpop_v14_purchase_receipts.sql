-- KpopHAVEN PH store, patch 040: send stock received (Contract v1.4 purchase receipts) to OmniSpace.
--
-- Run in KpopHAVEN's own Supabase project (SQL editor), by its owner. Nothing here changes a store table; it only
-- replaces one OmniSpace view and the OmniSpace read function, both in OmniSpace's own schemas.
--
-- Why (21 Dec 2026): the store's link sends an empty v14_purchase_receipts entity, so OmniSpace's Suppliers tab for
-- KpopHAVEN says "This organization does not send this data yet". The store keeps no purchase orders or deliveries,
-- but every stock-in it records is an inventory movement with no order and no return claim that adds units
-- (today: 240 "Opening stock" movements, 31 Dec 2023 to 19 Dec 2024, 11,355 units), and each product names its
-- supplier (HYBE, Fantagio; 15 products have none). This patch sends each such movement as one received line from
-- the product's supplier, or "Supplier not recorded". There is no promised date, so no delay is claimed.
-- Read-only check on 21 Dec 2026: 240 lines, 11,355 units (HYBE 48 / 2,139, Fantagio 12 / 576, not recorded 180 / 8,640).
--
-- After it runs, the next OmniSpace warehouse sync (loader/sync_v14.py, every run) copies the lines into
-- core.fact_purchase_receipts, and the Suppliers tab shows them for the period picked.
-- Undo: 040_kpop_v14_purchase_receipts_rollback.sql.

begin;

create or replace view omnispace_api.v14_purchase_receipts as
  select m.id::text                                   as source_receipt_item_id,
         coalesce(m.operation_key, m.id)::text        as receipt_id,
         null::text                                   as purchase_id,
         m.variant_id::text                           as source_variant_id,
         s.id::text                                   as supplier_id,
         coalesce(s.name, 'Supplier not recorded')    as supplier_name,
         null::date                                   as promised_receipt_date,
         omnispace_api.manila_date(m.created_at)      as actual_receipt_date,
         m.created_at                                 as received_at,
         m.on_hand_delta::numeric                     as received_qty,
         0::numeric                                   as damaged_or_returned_qty,
         m.created_at                                 as source_updated_at
    from public.inventory_movements m
    join public.product_variants pv on pv.id = m.variant_id
    join public.products p on p.id = pv.product_id
    left join public.suppliers s on s.id = p.supplier_id
   where m.order_id is null
     and m.return_claim_id is null
     and m.on_hand_delta > 0;

create or replace function omnispace_sync.get_v14_page(
  entity text,
  updated_since timestamp with time zone default '1970-01-01 00:00:00+00'::timestamp with time zone,
  after_key text default null::text,
  updated_until timestamp with time zone default null::timestamp with time zone,
  "limit" integer default 100)
returns jsonb
language plpgsql
stable security definer
set search_path to ''
as $function$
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
    select coalesce(jsonb_agg(row_to_json(t)), '[]'::jsonb),
           max(t.source_updated_at),
           (array_agg(t.promotion_id order by t.source_updated_at desc, t.promotion_id desc))[1]
      into v_rows, v_last_ts, v_last_key
      from (
        select *
          from omnispace_api.v14_promotions p
         where p.source_updated_at <= v_until
           and (
             p.source_updated_at > v_since
             or (p.source_updated_at = v_since and after_key is not null and p.promotion_id > after_key)
           )
         order by p.source_updated_at asc, p.promotion_id asc
         limit v_limit
      ) t;

  elsif entity = 'v14_purchase_receipts' then
    -- Patch 040: stock received, one line per stock-in movement (see the header).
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
end $function$;

commit;
