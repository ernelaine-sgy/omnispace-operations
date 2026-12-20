-- K-POP HAVEN PH — Contract v1.4 Views & Gateway Extension (Additive to 030_omnispace_sync_access.sql)
-- Preserves existing omnispace_sync.meta() and omnispace_sync.get_page() (v1.3) completely untouched.
-- Enforces the same omnispace_sync.allowed_user allowlist check and read-only access.
-- Prerequisite: 010_kpop_change_tracking.sql, 020_omnispace_api_adapter.sql, 030_omnispace_sync_access.sql.

create schema if not exists omnispace_api;
revoke all on schema omnispace_api from public, anon, authenticated;

create or replace view omnispace_api.v14_product_variants as
select
  p.id::text as source_product_id,
  v.id::text as source_variant_id,
  v.sku,
  p.name as product_name,
  c.name as category,
  a.name as artist_or_group,
  v.label as album_version,
  null::date as release_date,
  round(v.price_centavos / 100.0, 2) as price_php,
  coalesce(
    greatest(
      (to_jsonb(p)->>'omnispace_updated_at')::timestamptz,
      (to_jsonb(v)->>'omnispace_updated_at')::timestamptz
    ),
    '2026-01-01T00:00:00Z'::timestamptz
  ) as source_updated_at
from public.product_variants v
join public.products p on p.id = v.product_id
join public.categories c on c.id = p.category_id
left join public.artists a on a.id = p.artist_id;

create or replace view omnispace_api.v14_purchase_receipts as
select
  null::text as source_receipt_item_id,
  null::text as receipt_id,
  null::text as purchase_id,
  null::text as source_variant_id,
  null::text as supplier_id,
  null::text as supplier_name,
  null::date as promised_receipt_date,
  null::date as actual_receipt_date,
  null::timestamptz as received_at,
  null::numeric as received_qty,
  null::numeric as damaged_or_returned_qty,
  null::timestamptz as source_updated_at
where false;

create or replace view omnispace_api.v14_inventory_movements as
select
  m.id::text as source_movement_id,
  m.variant_id::text as source_variant_id,
  case
    when m.return_claim_id is not null then 'return_restock'
    when m.order_id is not null and m.on_hand_delta < 0 then 'sale'
    when m.order_id is not null and m.reserved_delta > 0 then 'reservation'
    when m.order_id is not null then 'reservation_release'
    else 'adjustment'
  end as movement_type,
  m.on_hand_delta as quantity_delta,
  m.created_at as movement_timestamp,
  i.on_hand - (
    select coalesce(sum(n.on_hand_delta), 0)
    from public.inventory_movements n
    where n.branch_id = m.branch_id
      and n.variant_id = m.variant_id
      and (n.created_at, n.id) >= (m.created_at, m.id)
  ) as opening_units,
  null::text as receipt_id,
  null::date as stock_receipt_date,
  m.created_at as source_updated_at
from public.inventory_movements m
join public.inventory i
  on i.branch_id = m.branch_id
 and i.variant_id = m.variant_id;

create or replace view omnispace_api.v14_promotions as
select
  v.id::text as promotion_id,
  v.code as promotion_name,
  null::numeric as promo_baseline,
  v.starts_at,
  v.expires_at as ends_at,
  coalesce(
    (to_jsonb(v)->>'omnispace_updated_at')::timestamptz,
    v.starts_at,
    '2026-01-01T00:00:00Z'::timestamptz
  ) as source_updated_at
from public.vouchers v;

revoke all on omnispace_api.v14_product_variants from public, anon, authenticated;
revoke all on omnispace_api.v14_purchase_receipts from public, anon, authenticated;
revoke all on omnispace_api.v14_inventory_movements from public, anon, authenticated;
revoke all on omnispace_api.v14_promotions from public, anon, authenticated;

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
