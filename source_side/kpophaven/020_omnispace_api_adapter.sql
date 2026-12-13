-- =====================================================================
-- KpopHAVEN PH -> OmniSpace API contract v1.3 (read-only adapter), version 2
-- Written for KPOP_HAVEN_PH_FINAL_SCHEMA.sql (the same schema that
-- 010_kpop_change_tracking.sql version 2 targets).
--
-- Everything lives in schema omnispace_api. Nothing in public is changed.
-- Prerequisites: 010_kpop_change_tracking.sql (version 2) must already be applied.
--
-- STATUS: proposed, for KpopHAVEN PH and the OmniSpace owner to review.
-- Tested only on a local PostgreSQL 16 copy of the final schema.
--
-- Source facts that shape this adapter:
--   * orders.placed_at is timestamptz (datetime precision, not date-only)
--   * prices are stored in centavos (bigint), not decimal
--   * order_items has no id column; the key is (order_id, variant_id)
--   * order-level discount (discount_centavos) and shipping (shipping_centavos)
--     are allocated across lines by the largest-remainder method
--   * the product grain is product_variants (each has its own SKU and price)
--   * fulfillment state and payment state are separate enums, not a single status
--   * walk_in boolean + fulfillment_method enum give the channel
--   * claims + refunds tables exist; returns are keyed by refund line
--   * no cost tracking (no purchase tables); cost_basis is always not_tracked
--   * tax is not broken out; tax_basis is not_tracked
-- =====================================================================
begin;

do $$ begin
  if not exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'orders'
      and column_name = 'omnispace_updated_at'
  ) then
    raise exception 'Run 010_kpop_change_tracking.sql (version 2) before this adapter.';
  end if;
end $$;

create schema if not exists omnispace_api;

-- ---------- configuration ----------
create table if not exists omnispace_api.config (key text primary key, value text not null);
insert into omnispace_api.config values
  ('organization_code', 'KPOP'),
  ('currency_code',     'PHP')
on conflict (key) do nothing;

-- Combined order status derived from fulfillment + payment states.
-- The contract requires one of: Pending, Processing, Completed, Cancelled.
-- Rule: Cancelled wins; then Completed; then any work in progress is Processing; else Pending.
create table if not exists omnispace_api.fulfillment_map (
  source_state text primary key,
  rank         integer not null    -- higher = more terminal
);
insert into omnispace_api.fulfillment_map values
  ('placed',           10),
  ('processing',       20),
  ('packed',           30),
  ('shipped',          40),
  ('ready_for_pickup', 40),
  ('completed',        50),
  ('cancelled',        90)
on conflict (source_state) do nothing;

-- ---------- helpers ----------
create or replace function omnispace_api.ms(ts timestamptz) returns timestamptz
language sql stable as $$ select date_trunc('milliseconds', ts) $$;

create or replace function omnispace_api.iso(ts timestamptz) returns text
language sql stable as $$
  select to_char(date_trunc('milliseconds', ts) at time zone 'UTC',
                 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')
$$;

create or replace function omnispace_api.money(n numeric) returns text
language sql immutable as $$ select to_char(round(n, 2), 'FM999999999990.00') $$;

-- Derive a single contract order_status from the two enums.
create or replace function omnispace_api.derive_status(
  p_fulfillment text, p_payment text
) returns text
language sql stable as $$
  select case
    when p_fulfillment = 'cancelled' then 'Cancelled'
    when p_fulfillment = 'completed' then 'Completed'
    when p_fulfillment in ('processing','packed','shipped','ready_for_pickup')
         or p_payment in ('awaiting_verification','paid','refund_pending','refunded')
      then 'Processing'
    else 'Pending'
  end
$$;

-- ---------- order lines ----------
-- order_items has no id; the record key is order_id:variant_id.
-- Order-level discount is split across lines by largest-remainder, same algorithm
-- as the ProGear adapter and the contract test suite.
-- Shipping is allocated the same way.
create or replace view omnispace_api.v_line_base as
with l as (
  select i.order_id, i.variant_id, i.quantity,
         i.unit_price_centavos,
         i.unit_price_centavos * i.quantity as gross_c,
         i.name_snapshot, i.sku_snapshot, i.variant_snapshot, i.artist_snapshot,
         o.reference as order_ref,
         o.fulfillment::text as fulfillment,
         o.payment::text as payment_st,
         o.walk_in,
         o.method::text as fulfillment_method,
         o.customer_id,
         o.branch_id,
         o.placed_at,
         o.discount_centavos as od_c,
         o.shipping_centavos as os_c,
         greatest(o.omnispace_updated_at, i.omnispace_updated_at) as updated_at,
         i.order_id || ':' || i.variant_id as item_key,
         row_number() over (partition by i.order_id order by i.variant_id) as line_no
  from public.order_items i
  join public.orders o on o.id = i.order_id
), f as (
  select l.*, sum(gross_c) over (partition by order_id) as base_c from l
),
-- discount allocation
gd as (
  select f.*,
         case when od_c < 0 then 'NEGATIVE_DISCOUNT'
              when od_c = 0 then null
              when base_c = 0 then 'ZERO_GROSS_WITH_DISCOUNT'
              when od_c > base_c then 'DISCOUNT_EXCEEDS_GROSS' end as disc_refusal
  from f
), hd as (
  select gd.*,
         case when disc_refusal is null and od_c > 0 then div(od_c * gross_c, base_c) else 0 end as disc_floor_c,
         case when disc_refusal is null and od_c > 0 then mod(od_c * gross_c, base_c) else 0 end as disc_rem_c
  from gd
), id as (
  select hd.*,
         od_c - sum(disc_floor_c) over (partition by order_id) as disc_leftover,
         row_number() over (partition by order_id order by disc_rem_c desc, variant_id) as disc_rk
  from hd
), disc_alloc as (
  select id.*,
         case when id.disc_refusal is null and id.od_c > 0
              then id.disc_floor_c + case when id.disc_rk <= id.disc_leftover then 1 else 0 end
              else 0 end as alloc_disc_c
  from id
),
-- shipping allocation (same largest-remainder on gross)
gs as (
  select disc_alloc.*,
         case when os_c < 0 then 'NEGATIVE_SHIPPING'
              when os_c = 0 then null
              when base_c = 0 then 'ZERO_GROSS_WITH_SHIPPING'
              end as ship_refusal
  from disc_alloc
), hs as (
  select gs.*,
         case when ship_refusal is null and os_c > 0 then div(os_c * gross_c, base_c) else 0 end as ship_floor_c,
         case when ship_refusal is null and os_c > 0 then mod(os_c * gross_c, base_c) else 0 end as ship_rem_c
  from gs
), is_ as (
  select hs.*,
         os_c - sum(ship_floor_c) over (partition by order_id) as ship_leftover,
         row_number() over (partition by order_id order by ship_rem_c desc, variant_id) as ship_rk
  from hs
)
select is_.*,
       case when is_.ship_refusal is null and is_.os_c > 0
            then is_.ship_floor_c + case when is_.ship_rk <= is_.ship_leftover then 1 else 0 end
            else 0 end as alloc_ship_c,
       case when is_.disc_refusal is not null then is_.disc_refusal
            when is_.ship_refusal is not null then is_.ship_refusal
            else null end as refusal
from is_;

-- Payment method: pick the first successful payment's method for each order.
create or replace view omnispace_api.v_order_payment as
select distinct on (p.order_id) p.order_id, p.method::text as payment_method
from public.payments p
join public.payment_events pe on pe.payment_id = p.id
where pe.kind = 'verified'
order by p.order_id, pe.occurred_at;

create or replace view omnispace_api.v_order_lines as
select omnispace_api.ms(x.updated_at) as source_updated_at,
       x.order_id::text || ':' || x.variant_id::text as record_key,
       jsonb_build_object(
         'source_order_id',      x.order_ref,
         'source_order_line_id', x.order_id::text || ':' || x.variant_id::text,
         'line_no',              x.line_no,
         'order_ts',             omnispace_api.iso(x.placed_at),
         'order_status',         omnispace_api.derive_status(x.fulfillment, x.payment_st),
         'source_status',        x.fulfillment || '/' || x.payment_st,
         'channel_type',         case when x.walk_in then 'Walk-in' else 'Online' end,
         'platform',             null,
         'region',               null,
         'province',             null,
         'city',                 null,
         'payment_method',       pm.payment_method,
         'customer_ref',         x.customer_id::text,
         'source_product_id',    x.variant_id::text,
         'quantity',             x.quantity,
         'unit_price',           omnispace_api.money(x.unit_price_centavos / 100.0),
         'discount_basis',       case when x.od_c > 0 then 'tracked' else 'not_tracked' end,
         'discount_amount',      omnispace_api.money(x.alloc_disc_c / 100.0),
         'tax_amount',           '0.00',
         'shipping_fee',         omnispace_api.money(x.alloc_ship_c / 100.0),
         'unit_cost',            null,
         'cost_basis',           'not_tracked',
         'currency_code',        (select value from omnispace_api.config where key = 'currency_code'),
         'source_updated_at',    omnispace_api.iso(x.updated_at),
         'product_identity',     'known',
         'item_name',            x.name_snapshot,
         'sku_snapshot',         x.sku_snapshot,
         'variant_snapshot',     x.variant_snapshot,
         'artist_snapshot',      x.artist_snapshot,
         'branch_id',            x.branch_id::text
       ) as record
from omnispace_api.v_line_base x
left join omnispace_api.v_order_payment pm on pm.order_id = x.order_id
where x.refusal is null;

-- ---------- returns (keyed by refund line, per amendment A2) ----------
-- KPOP has claims (damage/defect requests) and refunds (money back on a payment).
-- A refund is linked to a payment_event, which is linked to a payment, which is
-- linked to an order. The refund amount is a single value, not per-item.
-- Since refunds are not per-item, each refund becomes one return line.
create or replace view omnispace_api.v_returns as
select omnispace_api.ms(r.omnispace_updated_at) as source_updated_at,
       r.id::text as record_key,
       jsonb_build_object(
         'source_return_id',      r.id::text,
         'source_return_line_id', r.id::text,
         'source_order_id',       o.reference,
         'source_order_line_id',  null,         -- refund is order-level, not item-level
         'source_product_id',     null,         -- not item-specific
         'return_quantity',       1,            -- one refund event
         'refund_amount',         omnispace_api.money(r.amount_centavos / 100.0),
         'tax_refunded',          '0.00',
         'reason',                r.reason,
         'restocked',             null,         -- refund does not imply restock
         'returned_at',           omnispace_api.iso(coalesce(r.completed_at, r.created_at)),
         'currency_code',         (select value from omnispace_api.config where key = 'currency_code'),
         'channel_type',          null,
         'source_updated_at',     omnispace_api.iso(r.omnispace_updated_at),
         'is_deleted',            r.state::text not in ('approved', 'completed')
       ) as record
from public.refunds r
join public.payment_events pe on pe.id = r.payment_event_id
join public.payments p on p.id = pe.payment_id
join public.orders o on o.id = p.order_id;

-- ---------- products (one row per variant) ----------
create or replace view omnispace_api.v_products as
select omnispace_api.ms(greatest(v.omnispace_updated_at, p.omnispace_updated_at)) as source_updated_at,
       v.id::text as record_key,
       jsonb_build_object(
         'source_product_id', v.id::text,
         'sku',               v.sku,
         'product_name',      p.name || case when v.label <> '' and v.label <> p.name
                                             then ' (' || v.label || ')' else '' end,
         'category',          c.name,
         'subcategory',       a.name,         -- artist as subcategory
         'brand',             null,           -- no brand table
         'supplier',          s.name,
         'list_price',        omnispace_api.money(v.price_centavos / 100.0),
         'unit_cost',         null,
         'cost_basis',        'not_tracked',
         'is_active',         p.published and p.archived_at is null and v.sellable,
         'source_updated_at', omnispace_api.iso(greatest(v.omnispace_updated_at, p.omnispace_updated_at))
       ) as record
from public.product_variants v
join public.products p on p.id = v.product_id
left join public.categories c on c.id = p.category_id
left join public.artists a on a.id = p.artist_id
left join public.suppliers s on s.id = p.supplier_id;

-- ---------- control totals (Completed orders, per Manila date) ----------
create or replace view omnispace_api.v_control_totals as
select omnispace_api.ms(max(x.updated_at)) as source_updated_at,
       ((x.placed_at at time zone 'Asia/Manila')::date)::text as record_key,
       jsonb_build_object(
         'control_date',      ((x.placed_at at time zone 'Asia/Manila')::date)::text,
         'order_lines',       count(*) filter (where omnispace_api.derive_status(x.fulfillment, x.payment_st) = 'Completed'),
         'net_sales',         omnispace_api.money(
                                coalesce(sum(x.gross_c - x.alloc_disc_c) filter (
                                  where omnispace_api.derive_status(x.fulfillment, x.payment_st) = 'Completed'
                                ), 0) / 100.0),
         'source_updated_at', omnispace_api.iso(max(x.updated_at))
       ) as record
from omnispace_api.v_line_base x
where x.refusal is null
group by ((x.placed_at at time zone 'Asia/Manila')::date)::text;

-- ---------- not supported by this source ----------
create or replace view omnispace_api.v_expenses as
  select null::timestamptz as source_updated_at, null::text as record_key, null::jsonb as record where false;
create or replace view omnispace_api.v_targets as
  select null::timestamptz as source_updated_at, null::text as record_key, null::jsonb as record where false;

-- ---------- diagnostics: withheld rows ----------
create or replace view omnispace_api.v_withheld as
select 'order_lines'::text as entity,
       x.order_id::text || ':' || x.variant_id::text as record_key,
       x.order_ref as reference,
       x.refusal as reason,
       x.gross_c / 100.0 as net_amount
from omnispace_api.v_line_base x
where x.refusal is not null;

-- ---------- the API ----------
create or replace function omnispace_api.meta() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'organization_code',    (select value from omnispace_api.config where key = 'organization_code'),
    'contract_version',     '1.3',
    'timezone',             'Asia/Manila',
    'currency_code',        (select value from omnispace_api.config where key = 'currency_code'),
    'order_time_precision', 'datetime',
    'tax_basis',            'not_tracked',
    'supports', jsonb_build_object(
      'returns',           true,
      'expenses',          false,
      'targets',           false,
      'inventory_history', false,
      'channel',           true))
$$;

create or replace function omnispace_api.get_page(
  p_entity text, p_updated_since text, p_after_key text default null,
  p_updated_until text default null, p_limit integer default 500
) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  c_ts constant text := '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$';
  v_view  text;
  v_since timestamptz;
  v_until timestamptz;
  v_data  jsonb := '[]'::jsonb;
  v_count integer := 0;
  v_next  jsonb := null;
  v_last_t text;
  v_last_k text;
  r record;
begin
  v_view := case p_entity
    when 'order_lines'    then 'v_order_lines'
    when 'returns'        then 'v_returns'
    when 'products'       then 'v_products'
    when 'control_totals' then 'v_control_totals'
    when 'expenses'       then 'v_expenses'
    when 'targets'        then 'v_targets' end;
  if v_view is null then
    if p_entity = 'inventory_snapshots' then
      raise exception 'ENTITY_NOT_IMPLEMENTED: inventory_snapshots' using errcode = 'PT501';
    end if;
    raise exception 'UNKNOWN_ENTITY' using errcode = 'PT400';
  end if;
  if p_updated_since is null or p_updated_since !~ c_ts then
    raise exception 'BAD_UPDATED_SINCE' using errcode = 'PT400';
  end if;
  if p_updated_until is not null and p_updated_until !~ c_ts then
    raise exception 'BAD_UPDATED_UNTIL' using errcode = 'PT400';
  end if;
  if p_after_key is not null and (p_after_key = '' or p_after_key <> btrim(p_after_key) or length(p_after_key) > 64) then
    raise exception 'BAD_AFTER_KEY' using errcode = 'PT400';
  end if;
  if p_limit is null or p_limit < 1 or p_limit > 1000 then
    raise exception 'BAD_LIMIT' using errcode = 'PT400';
  end if;
  begin
    v_since := p_updated_since::timestamptz;
    v_until := coalesce(p_updated_until::timestamptz, date_trunc('milliseconds', now() - interval '60 seconds'));
  exception when datetime_field_overflow or invalid_datetime_format then
    raise exception 'IMPOSSIBLE_DATE' using errcode = 'PT400';
  end;
  if v_until < v_since then
    raise exception 'UPDATED_UNTIL_BEFORE_SINCE' using errcode = 'PT400';
  end if;

  for r in execute format(
    'select source_updated_at, record_key, record from omnispace_api.%I
      where source_updated_at <= $3
        and case when $2 is null then source_updated_at >= $1
                 else (source_updated_at, record_key collate "C") > ($1, $2 collate "C") end
      order by source_updated_at, record_key collate "C"
      limit $4 + 1', v_view)
    using v_since, p_after_key, v_until, p_limit
  loop
    if v_count = p_limit then
      v_next := jsonb_build_object('updated_at', v_last_t, 'key', v_last_k);
      exit;
    end if;
    v_data := v_data || jsonb_build_array(r.record);
    v_count := v_count + 1;
    v_last_t := omnispace_api.iso(r.source_updated_at);
    v_last_k := r.record_key;
  end loop;

  return jsonb_build_object(
    'contract_version', '1.3', 'entity', p_entity,
    'generated_at',  omnispace_api.iso(now()),
    'updated_since', omnispace_api.iso(v_since),
    'after_key',     p_after_key,
    'updated_until', omnispace_api.iso(v_until),
    'count', v_count, 'next', v_next, 'data', v_data);
end $$;

-- ---------- access ----------
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'omnispace_reader') then
    create role omnispace_reader nologin;
  end if;
end $$;
revoke all on schema omnispace_api from public;
revoke all on all tables in schema omnispace_api from public, anon, authenticated;
revoke all on function omnispace_api.get_page(text, text, text, text, integer) from public, anon, authenticated;
revoke all on function omnispace_api.meta() from public, anon, authenticated;
grant usage on schema omnispace_api to omnispace_reader;
grant execute on function omnispace_api.get_page(text, text, text, text, integer) to omnispace_reader;
grant execute on function omnispace_api.meta() to omnispace_reader;

comment on schema omnispace_api is
  'KpopHAVEN PH -> OmniSpace contract v1.3 adapter. Read-only; nothing in public is changed.';

commit;
