-- Contract v1.4 central tables & reporting views for product variants, suppliers/purchase receipts,
-- inventory movements, and promotions. All tables have RLS enabled and read-only api.* views.

create table if not exists core.dim_product_variant (
  variant_row_id bigint generated always as identity primary key,
  org_key        smallint not null references org.organization (org_key) on delete restrict,
  source_product_id text not null,
  source_variant_id text not null,
  sku            text,
  product_name   text,
  category       text,
  size           text,
  color          text,
  material       text,
  sport_tag      text[],
  season         text,
  audience       text[],
  price_php      numeric(14,2),
  updated_at     timestamptz not null default now(),
  unique (org_key, source_variant_id)
);

create table if not exists core.fact_purchase_receipts (
  receipt_row_id          bigint generated always as identity primary key,
  org_key                 smallint not null references org.organization (org_key) on delete restrict,
  source_receipt_item_id  text not null,
  receipt_id              text,
  purchase_id             text,
  source_variant_id       text,
  supplier_id             text,
  supplier_name           text not null,
  promised_receipt_date   date,
  actual_receipt_date     date,
  received_at             timestamptz,
  received_qty            int not null default 0,
  damaged_or_returned_qty int,
  created_at              timestamptz not null default now(),
  unique (org_key, source_receipt_item_id)
);

create table if not exists core.fact_inventory_movements (
  movement_row_id    bigint generated always as identity primary key,
  org_key            smallint not null references org.organization (org_key) on delete restrict,
  source_movement_id text not null,
  source_variant_id  text,
  movement_type      text not null,
  quantity_delta     int not null,
  movement_timestamp timestamptz not null,
  opening_units      int,
  receipt_id         text,
  stock_receipt_date date,
  created_at         timestamptz not null default now(),
  unique (org_key, source_movement_id)
);

create table if not exists core.dim_promotion (
  promo_row_id   bigint generated always as identity primary key,
  org_key        smallint not null references org.organization (org_key) on delete restrict,
  promotion_id   text not null,
  promotion_name text,
  promo_baseline numeric(14,2),
  starts_at      timestamptz,
  ends_at        timestamptz,
  updated_at     timestamptz not null default now(),
  unique (org_key, promotion_id)
);

alter table core.dim_product_variant enable row level security;
alter table core.fact_purchase_receipts enable row level security;
alter table core.fact_inventory_movements enable row level security;
alter table core.dim_promotion enable row level security;

revoke all on core.dim_product_variant, core.fact_purchase_receipts, core.fact_inventory_movements, core.dim_promotion from public, anon;
grant select on core.dim_product_variant, core.fact_purchase_receipts, core.fact_inventory_movements, core.dim_promotion to authenticated;
grant all on core.dim_product_variant, core.fact_purchase_receipts, core.fact_inventory_movements, core.dim_promotion to omnispace_worker;

create policy v14_variant_select on core.dim_product_variant for select to authenticated using (app.can_see_org(org_key));
create policy v14_receipt_select on core.fact_purchase_receipts for select to authenticated using (app.can_see_org(org_key));
create policy v14_movement_select on core.fact_inventory_movements for select to authenticated using (app.can_see_org(org_key));
create policy v14_promo_select on core.dim_promotion for select to authenticated using (app.can_see_org(org_key));

create or replace view api.v_v14_product_variants with (security_invoker = true) as
  select o.org_code, v.source_product_id, v.source_variant_id, v.sku, v.product_name, v.category,
         v.size, v.color, v.material, v.sport_tag, v.season, v.audience, v.price_php, v.updated_at
    from core.dim_product_variant v
    join org.organization o on o.org_key = v.org_key;

create or replace view api.v_v14_supplier_receipts with (security_invoker = true) as
  select o.org_code, r.supplier_id, r.supplier_name,
         count(*)::int as receipt_lines,
         sum(r.received_qty)::int as total_received_qty,
         sum(coalesce(r.damaged_or_returned_qty, 0))::int as total_damaged_qty,
         min(r.actual_receipt_date) as first_receipt_date,
         max(r.actual_receipt_date) as latest_receipt_date,
         round(avg(case when r.promised_receipt_date is not null and r.actual_receipt_date is not null
                        then (r.actual_receipt_date - r.promised_receipt_date) end)::numeric, 1) as avg_delay_days
    from core.fact_purchase_receipts r
    join org.organization o on o.org_key = r.org_key
   group by o.org_code, r.supplier_id, r.supplier_name;

create or replace view api.v_v14_inventory_movements with (security_invoker = true) as
  select o.org_code, m.movement_type,
         count(*)::int as movement_count,
         sum(m.quantity_delta)::int as net_quantity_delta,
         min(m.movement_timestamp) as earliest_movement_at,
         max(m.movement_timestamp) as latest_movement_at
    from core.fact_inventory_movements m
    join org.organization o on o.org_key = m.org_key
   group by o.org_code, m.movement_type;

grant select on api.v_v14_product_variants, api.v_v14_supplier_receipts, api.v_v14_inventory_movements to authenticated;
