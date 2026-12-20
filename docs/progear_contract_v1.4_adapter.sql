-- ProGear PH (PSG) — Approved Revised Contract v1.4 Read-Only Adapter Views
-- Target: Production ONLY (chirlzxkhscwfjhkwqug). NEVER install or connect Staging-v2 (wdhtqcsfprttjfidvyzq).
-- Preserves all existing v1.3 views untouched; keeps omnispace_api unexposed.

create or replace view omnispace_api.v14_product_variants as
with act as (
  select pa.product_id, array_agg(distinct a.name order by a.name) as sport_tag
  from public.product_activities pa
  join public.activities a on a.id = pa.activity_id
  group by pa.product_id
),
aud as (
  select pa.product_id, array_agg(distinct pa.audience order by pa.audience) as audience
  from public.product_audiences pa
  group by pa.product_id
)
select
  pv.product_id::text as source_product_id,
  pv.id::text as source_variant_id,
  pv.sku,
  p.name as product_name,
  d.name as category,
  pv.size,
  pv.color,
  pv.material,
  coalesce(act.sport_tag, '{}'::text[]) as sport_tag,
  null::text as season,
  coalesce(aud.audience, '{}'::text[]) as audience,
  pv.price::numeric(14,2) as price_php,
  greatest(pv.updated_at, p.updated_at) as source_updated_at
from public.product_variants pv
join public.products p on p.id = pv.product_id
left join public.departments d on d.id = p.department_id
left join act on act.product_id = p.id
left join aud on aud.product_id = p.id;

create or replace view omnispace_api.v14_purchase_receipts as
select
  pri.id::text as source_receipt_item_id,
  pri.receipt_id::text as receipt_id,
  pr.purchase_id::text as purchase_id,
  pri.variant_id::text as source_variant_id,
  pu.supplier_id::text as supplier_id,
  s.name as supplier_name,
  null::date as promised_receipt_date,
  (pr.received_at at time zone 'Asia/Manila')::date as actual_receipt_date,
  pr.received_at,
  pri.quantity_received::int as received_qty,
  null::int as damaged_or_returned_qty,
  coalesce(pri.created_at, pr.created_at, pr.received_at) as source_updated_at
from public.purchase_receipt_items pri
join public.purchase_receipts pr on pr.id = pri.receipt_id
join public.purchases pu on pu.id = pr.purchase_id
join public.suppliers s on s.id = pu.supplier_id;

create or replace view omnispace_api.v14_inventory_movements as
select
  im.id::text as source_movement_id,
  im.variant_id::text as source_variant_id,
  im.movement_type,
  im.quantity_change::int as quantity_delta,
  im.created_at as movement_timestamp,
  null::int as opening_units,
  pr.id::text as receipt_id,
  case when pr.received_at is not null
       then (pr.received_at at time zone 'Asia/Manila')::date
       else null end as stock_receipt_date,
  im.created_at as source_updated_at
from public.inventory_movements im
left join public.purchase_receipts pr
  on im.reference_type = 'Purchase Receipt'
 and pr.id = im.reference_id
 and pr.location_id = im.location_id
 and im.movement_type = 'Purchase'
 and exists (
   select 1 from public.purchase_receipt_items i
   where i.receipt_id = pr.id
     and i.variant_id = im.variant_id
     and i.quantity_received = im.quantity_change
 );

create or replace view omnispace_api.v14_promotions as
select
  null::text as promotion_id,
  null::text as promotion_name,
  null::numeric(14,2) as promo_baseline,
  null::timestamptz as starts_at,
  null::timestamptz as ends_at,
  null::timestamptz as source_updated_at
where false;
