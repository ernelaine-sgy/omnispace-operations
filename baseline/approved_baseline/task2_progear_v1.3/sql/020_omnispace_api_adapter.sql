-- =====================================================================
-- ProSportsGear PH -> OmniSpace API contract v1.2 (read-only adapter)
-- Everything lives in schema omnispace_api. Nothing in public is changed.
-- Provisional rules are marked PROVISIONAL and name the decision that owns them.
-- =====================================================================
begin;

create schema if not exists omnispace_api;

-- ---------- configuration ----------
create table if not exists omnispace_api.config (
  key text primary key, value text not null
);
insert into omnispace_api.config values
  ('organization_code', 'PSG'),       -- PROVISIONAL: must equal the connection row in OmniSpace
  ('currency_code',     'PHP')
on conflict (key) do nothing;

-- PROVISIONAL (Task 5 owns the final mapping): source status -> standard status
create table if not exists omnispace_api.status_map (
  source_status text primary key,
  order_status  text not null check (order_status in ('Pending','Processing','Completed','Cancelled'))
);
insert into omnispace_api.status_map values
  ('Pending','Pending'), ('Confirmed','Processing'), ('Processing','Processing'),
  ('Ready for Pickup','Processing'), ('Completed','Completed'), ('Cancelled','Cancelled')
on conflict (source_status) do nothing;

-- ---------- helpers ----------
create or replace function omnispace_api.ms(ts timestamptz) returns timestamptz
language sql stable as $$ select date_trunc('milliseconds', ts) $$;

create or replace function omnispace_api.iso(ts timestamptz) returns text
language sql stable as $$
  select to_char(date_trunc('milliseconds', ts) at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')
$$;

create or replace function omnispace_api.money(n numeric) returns text
language sql immutable as $$ select to_char(round(n, 2), 'FM999999999990.00') $$;

-- ---------- order lines ----------
-- Order-level discount is split over lines in whole centavos, largest remainder first,
-- earlier line wins a tie. Same rule as allocate() in the contract tests.
create or replace view omnispace_api.v_line_base as
with l as (
  select si.id as sale_item_id, si.sale_id, si.variant_id, si.quantity, si.unit_price,
         round(si.quantity * si.unit_price * 100)::numeric as gross_c,
         s.order_number, s.order_date, s.status, s.payment_method, s.customer_id,
         round(s.discount * 100)::numeric as od_c,
         greatest(s.updated_at, si.updated_at) as updated_at,
         row_number() over (partition by si.sale_id order by si.id) as line_no
  from public.sale_items si
  join public.sales s on s.id = si.sale_id
), f as (
  select l.*, sum(gross_c) over (partition by sale_id) as base_c from l
), g as (
  select f.*,
         case when od_c < 0 then 'NEGATIVE_INPUT'
              when od_c = 0 then null
              when base_c = 0 then 'ZERO_GROSS_WITH_AMOUNT'
              when od_c > base_c then 'AMOUNT_EXCEEDS_GROSS' end as refusal
  from f
), h as (
  select g.*,
         case when refusal is null and od_c > 0 then div(od_c * gross_c, base_c) else 0 end as floor_c,
         case when refusal is null and od_c > 0 then mod(od_c * gross_c, base_c) else 0 end as rem_c
  from g
), i as (
  select h.*,
         od_c - sum(floor_c) over (partition by sale_id) as leftover,
         row_number() over (partition by sale_id order by rem_c desc, sale_item_id) as rk
  from h
)
select i.sale_item_id, i.sale_id, i.variant_id, i.quantity, i.unit_price, i.gross_c,
       i.order_number, i.order_date, i.status, i.payment_method, i.customer_id,
       i.updated_at, i.line_no, i.refusal,
       case when i.refusal is null and i.od_c > 0
            then i.floor_c + case when i.rk <= i.leftover then 1 else 0 end
            else 0 end as alloc_c
from i;

-- Cost per unit as of the order date (PROVISIONAL, decision D1):
-- the most recent Received purchase of the variant dated on or before the Manila order date.
create or replace view omnispace_api.v_line_costed as
select b.*, c.unit_cost, c.cost_ts
from omnispace_api.v_line_base b
left join lateral (
  select pi.unit_cost, greatest(pu.updated_at, pi.updated_at) as cost_ts
  from public.purchase_items pi
  join public.purchases pu on pu.id = pi.purchase_id
  where pi.variant_id = b.variant_id
    and pu.status = 'Received'
    and pu.purchase_date <= (b.order_date at time zone 'Asia/Manila')::date
  order by pu.purchase_date desc, pi.id desc
  limit 1
) c on true;

create or replace view omnispace_api.v_order_lines as
select omnispace_api.ms(greatest(x.updated_at, x.cost_ts)) as source_updated_at,
       x.sale_item_id::text as record_key,
       jsonb_build_object(
         'source_order_id',      x.order_number,
         'source_order_line_id', x.sale_item_id::text,
         'line_no',              x.line_no,
         'order_ts',             omnispace_api.iso(x.order_date),
         'order_status',         m.order_status,
         'source_status',        x.status,
         'channel_type',         null,          -- PROVISIONAL (D3): no channel in source
         'platform', null, 'region', null, 'province', null, 'city', null,
         'payment_method',       x.payment_method,
         'customer_ref',         x.customer_id::text,
         'source_product_id',    x.variant_id::text,   -- variant is the product grain (Task 3 confirms)
         'quantity',             x.quantity,
         'unit_price',           omnispace_api.money(x.unit_price),
         'discount_basis',       'tracked',           -- sales.discount is recorded by the source
         'discount_amount',      omnispace_api.money(x.alloc_c / 100.0),
         'tax_amount',           '0.00',        -- PROVISIONAL (D4): tax not tracked
         'shipping_fee',         '0.00',        -- not tracked
         'unit_cost',            omnispace_api.money(x.unit_cost),
         'cost_basis',           case when x.unit_cost is null then 'not_tracked' else 'standard' end,  -- standard = estimated from purchases, not recorded at sale (D1)
         'currency_code',        (select value from omnispace_api.config where key = 'currency_code'),
         'source_updated_at',    omnispace_api.iso(greatest(x.updated_at, x.cost_ts))
       ) as record
from omnispace_api.v_line_costed x
join omnispace_api.status_map m on m.source_status = x.status
where x.refusal is null;   -- a line with no cost is still sent: unit_cost null, cost_basis not_tracked (D6)

-- ---------- returns ----------
create or replace view omnispace_api.v_return_base as
with w as (
  select ri.id as ri_id, ri.return_id, ri.sale_item_id, ri.quantity, ri.restock,
         greatest(r.updated_at, ri.updated_at) as updated_at,
         r.return_number, r.return_date, r.reason, r.status, r.sale_id,
         s.order_number, si.variant_id, si.sale_id as item_sale_id,
         round(ri.quantity * si.unit_price * 100)::numeric as w_c,
         round(r.refund_amount * 100)::numeric as refund_c
  from public.return_items ri
  join public.returns r on r.id = ri.return_id
  join public.sales s on s.id = r.sale_id
  join public.sale_items si on si.id = ri.sale_item_id
), f as (
  select w.*, sum(w_c) over (partition by return_id) as base_c from w
), g as (
  select f.*,
         case when item_sale_id <> sale_id then 'RETURN_LINE_SALE_MISMATCH'
              when refund_c > 0 and base_c = 0 then 'ZERO_WEIGHT_WITH_REFUND' end as refusal
  from f
), h as (
  select g.*,
         case when refusal is null and refund_c > 0 then div(refund_c * w_c, base_c) else 0 end as floor_c,
         case when refusal is null and refund_c > 0 then mod(refund_c * w_c, base_c) else 0 end as rem_c
  from g
), i as (
  select h.*, refund_c - sum(floor_c) over (partition by return_id) as leftover,
         row_number() over (partition by return_id order by rem_c desc, ri_id) as rk
  from h
)
select i.*, case when i.refusal is null and i.refund_c > 0
                 then i.floor_c + case when i.rk <= i.leftover then 1 else 0 end else 0 end as alloc_c
from i;

-- PROVISIONAL: only Approved or Completed returns count. Any other status is sent as a
-- tombstone (is_deleted = true) so a return that was later rejected stops counting.
create or replace view omnispace_api.v_returns as
select omnispace_api.ms(x.updated_at) as source_updated_at,
       x.ri_id::text as record_key,
       jsonb_build_object(
         'source_return_id',      x.return_number,
         'source_return_line_id', x.ri_id::text,
         'source_order_id',       x.order_number,
         'source_order_line_id',  x.sale_item_id::text,
         'source_product_id',     x.variant_id::text,
         'return_quantity',       x.quantity,
         'refund_amount',         omnispace_api.money(x.alloc_c / 100.0),
         'tax_refunded',          '0.00',
         'reason',                x.reason,
         'restocked',             x.restock,
         'returned_at',           omnispace_api.iso(x.return_date),
         'currency_code',         (select value from omnispace_api.config where key = 'currency_code'),
         'channel_type',          null,
         'source_updated_at',     omnispace_api.iso(x.updated_at),
         'is_deleted',            x.status not in ('Approved', 'Completed')
       ) as record
from omnispace_api.v_return_base x
where x.refusal is null;

-- ---------- products (one row per variant) ----------
create or replace view omnispace_api.v_product_base as
select v.id as variant_id, v.sku, v.price, v.size, v.color, v.material,
       p.name as product_name, p.is_active as p_active, v.is_active as v_active,
       d.name as department, b.name as brand,
       greatest(v.updated_at, p.updated_at) as updated_at,
       c.unit_cost, c.cost_ts
from public.product_variants v
join public.products p on p.id = v.product_id
join public.departments d on d.id = p.department_id
left join public.brands b on b.id = p.brand_id
left join lateral (
  select pi.unit_cost, greatest(pu.updated_at, pi.updated_at) as cost_ts
  from public.purchase_items pi
  join public.purchases pu on pu.id = pi.purchase_id
  where pi.variant_id = v.id and pu.status = 'Received'
  order by pu.purchase_date desc, pi.id desc
  limit 1
) c on true;

create or replace view omnispace_api.v_products as
select omnispace_api.ms(greatest(x.updated_at, x.cost_ts)) as source_updated_at,
       x.variant_id::text as record_key,
       jsonb_build_object(
         'source_product_id', x.variant_id::text,
         'sku',               x.sku,
         'product_name',      x.product_name
                              || coalesce(' (' || nullif(concat_ws(', ', x.size, x.color, x.material), '') || ')', ''),
         'category',          x.department,
         'subcategory',       null,              -- activities are many-to-many; Task 3 decides
         'brand',             x.brand,
         'list_price',        omnispace_api.money(x.price),
         'unit_cost',         omnispace_api.money(x.unit_cost),
         'cost_basis',        case when x.unit_cost is null then 'not_tracked' else 'standard' end,
         'is_active',         x.p_active and x.v_active,
         'source_updated_at', omnispace_api.iso(greatest(x.updated_at, x.cost_ts))
       ) as record
from omnispace_api.v_product_base x;

-- ---------- control totals (Completed orders, per Manila date) ----------
-- source_updated_at covers every line of the date, whatever its status, so an order that
-- leaves Completed makes the date's row change again.
create or replace view omnispace_api.v_control_totals as
select omnispace_api.ms(max(b.updated_at)) as source_updated_at,
       ((b.order_date at time zone 'Asia/Manila')::date)::text as record_key,
       jsonb_build_object(
         'control_date',      ((b.order_date at time zone 'Asia/Manila')::date)::text,
         'order_lines',       count(*) filter (where m.order_status = 'Completed'),
         'net_sales',         omnispace_api.money(coalesce(sum(b.gross_c - b.alloc_c) filter (where m.order_status = 'Completed'), 0) / 100.0),
         'source_updated_at', omnispace_api.iso(max(b.updated_at))
       ) as record
from omnispace_api.v_line_base b
left join omnispace_api.status_map m on m.source_status = b.status
group by ((b.order_date at time zone 'Asia/Manila')::date)::text;

-- ---------- not supported by this source (declared in meta) ----------
create or replace view omnispace_api.v_expenses as
  select null::timestamptz as source_updated_at, null::text as record_key, null::jsonb as record where false;
create or replace view omnispace_api.v_targets as
  select null::timestamptz as source_updated_at, null::text as record_key, null::jsonb as record where false;

-- ---------- diagnostics: rows the adapter could not send, and why ----------
create or replace view omnispace_api.v_withheld as
select 'order_lines'::text as entity, x.sale_item_id::text as record_key, x.order_number as reference,
       case when x.refusal is not null then 'DISCOUNT_ALLOCATION_REFUSED:' || x.refusal
            else 'UNMAPPED_STATUS:' || x.status end as reason,
       (x.gross_c - x.alloc_c) / 100.0 as net_amount
from omnispace_api.v_line_costed x
left join omnispace_api.status_map m on m.source_status = x.status
where x.refusal is not null or m.order_status is null
union all
select 'returns', x.ri_id::text, x.return_number, 'RETURN_ALLOCATION_REFUSED:' || x.refusal, x.refund_c / 100.0
from omnispace_api.v_return_base x where x.refusal is not null
;

-- Cost gaps are no longer a reason to withhold. They are listed here so they stay visible.
create or replace view omnispace_api.v_cost_gaps as
select 'order_lines'::text as entity, x.sale_item_id::text as record_key, x.order_number as reference, (x.gross_c - x.alloc_c) / 100.0 as net_amount
from omnispace_api.v_line_costed x where x.refusal is null and x.unit_cost is null
union all
select 'products', x.variant_id::text, x.sku, null from omnispace_api.v_product_base x where x.unit_cost is null;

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
    'supports', jsonb_build_object('returns', true, 'expenses', false, 'targets', false,
                                   'inventory_history', false, 'channel', false))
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
      raise exception 'ENTITY_NOT_IMPLEMENTED: inventory_snapshots waits for the Task 3 snapshot grain' using errcode = 'PT501';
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

-- ---------- access: one read-only role that can run two functions and nothing else ----------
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

commit;
