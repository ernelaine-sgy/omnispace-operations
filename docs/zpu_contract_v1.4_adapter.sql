-- ZPU Computers PH (ZPU) — Proposed Contract v1.4 Read-Only Adapter Views
-- Scoped strictly to the fields ZPU already tracks (purchase receipts and stock movements),
-- matching the schema of receipts.json and stock_movements.json.
-- Preserves all existing v1.3 views untouched; keeps omnispace_api unexposed.

-- 1. Purchase Receipts (mapped from ZPU's purchase orders & PO receipt lines)
-- Replace the placeholder SELECT below with your underlying PO / PO line tables so it outputs
-- these exact Contract v1.4 columns:
create or replace view omnispace_api.v14_purchase_receipts as
select
  r.source_receipt_line_id::text as source_receipt_item_id,
  r.source_po_id::text as receipt_id,
  r.source_po_id::text as purchase_id,
  r.source_product_id::text as source_variant_id,
  null::text as supplier_id,
  r.supplier_name::text as supplier_name,
  (r.promised_receipt_date at time zone 'Asia/Manila')::date as promised_receipt_date,
  (r.actual_receipt_date at time zone 'Asia/Manila')::date as actual_receipt_date,
  r.actual_receipt_date::timestamptz as received_at,
  r.received_qty::int as received_qty,
  r.damaged_qty::int as damaged_or_returned_qty,
  r.updated_at::timestamptz as source_updated_at
from (
  -- TODO (ZPU team): point this subquery at your purchase_orders / purchase_order_items tables
  -- using the exact same column mapping you used to export receipts.json.
  select
    null::text as source_receipt_line_id,
    null::text as source_po_id,
    null::text as source_product_id,
    null::text as supplier_name,
    null::timestamptz as promised_receipt_date,
    null::timestamptz as actual_receipt_date,
    null::int as received_qty,
    null::int as damaged_qty,
    null::timestamptz as updated_at
  where false
) r;

-- 2. Inventory Movements (mapped from ZPU's stock movements)
create or replace view omnispace_api.v14_inventory_movements as
select
  m.source_movement_id::text as source_movement_id,
  m.source_product_id::text as source_variant_id,
  m.movement_type::text as movement_type,
  m.quantity_delta::int as quantity_delta,
  m.occurred_at::timestamptz as movement_timestamp,
  null::int as opening_units,
  null::text as receipt_id,
  case when m.movement_type = 'purchase_receipt'
       then (m.occurred_at at time zone 'Asia/Manila')::date
       else null end as stock_receipt_date,
  m.occurred_at::timestamptz as source_updated_at
from (
  -- TODO (ZPU team): point this subquery at your stock_movements table
  -- using the exact same column mapping you used to export stock_movements.json.
  select
    null::text as source_movement_id,
    null::text as source_product_id,
    null::text as movement_type,
    null::int as quantity_delta,
    null::timestamptz as occurred_at
  where false
) m;

-- 3. Product Variants & Promotions (not tracked by ZPU; empty placeholders)
create or replace view omnispace_api.v14_product_variants as
select
  null::text as source_product_id,
  null::text as source_variant_id,
  null::text as sku,
  null::text as product_name,
  null::text as category,
  null::text as size,
  null::text as color,
  null::text as material,
  null::text[] as sport_tag,
  null::text as season,
  null::text[] as audience,
  null::numeric(14,2) as price_php,
  null::timestamptz as source_updated_at
where false;

create or replace view omnispace_api.v14_promotions as
select
  null::text as promotion_id,
  null::text as promotion_name,
  null::numeric(14,2) as promo_baseline,
  null::timestamptz as starts_at,
  null::timestamptz as ends_at,
  null::timestamptz as source_updated_at
where false;
