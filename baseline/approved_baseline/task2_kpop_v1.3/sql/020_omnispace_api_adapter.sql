-- =====================================================================
-- KpopHAVEN PH -> OmniSpace API contract v1.2 (read-only adapter)
-- Everything lives in schema omnispace_api. Nothing in public is changed.
-- Provisional rules are marked PROVISIONAL and name the decision that owns them.
-- Source facts that shape this file:
--   * orders.order_date is a DATE (no time of day)
--   * no cost, no discount, no tax, no shipping, no payment method, no returns table
--   * order_items.product_id becomes NULL when a product is deleted
-- =====================================================================
begin;
create schema if not exists omnispace_api;

create table if not exists omnispace_api.config (key text primary key, value text not null);
insert into omnispace_api.config values
  ('organization_code', 'KPOP'),      -- PROVISIONAL: must equal the connection row in OmniSpace
  ('currency_code',     'PHP'),
  ('deleted_product_id','KPOP-DELETED-PRODUCT')
on conflict (key) do nothing;

-- PROVISIONAL (Task 5 owns the final mapping). The source has no terminal state for pickup
-- orders: 'Ready for Pickup' is never followed by a status for "picked up".
create table if not exists omnispace_api.status_map (
  source_status text primary key,
  order_status  text not null check (order_status in ('Pending','Processing','Completed','Cancelled'))
);
insert into omnispace_api.status_map values
  ('Pending','Pending'), ('Processing','Processing'), ('Paid','Processing'),
  ('Ready for Pickup','Processing'), ('Shipped','Completed'), ('Cancelled','Cancelled')
on conflict (source_status) do nothing;

create or replace function omnispace_api.ms(ts timestamptz) returns timestamptz
language sql stable as $$ select date_trunc('milliseconds', ts) $$;
create or replace function omnispace_api.iso(ts timestamptz) returns text
language sql stable as $$ select to_char(date_trunc('milliseconds', ts) at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"') $$;
create or replace function omnispace_api.money(n numeric) returns text
language sql immutable as $$ select to_char(round(n, 2), 'FM999999999990.00') $$;
-- A date-only order is sent as the START of that day in Manila, expressed in UTC.
create or replace function omnispace_api.day_start(d date) returns timestamptz
language sql immutable as $$ select d::timestamp at time zone 'Asia/Manila' $$;

-- ---------- order lines ----------
create or replace view omnispace_api.v_line_base as
select i.id as item_id, i.order_id, i.product_id, i.item_name, i.quantity, i.unit_price,
       round(i.quantity * i.unit_price * 100)::numeric as gross_c,
       o.order_no, o.order_date, o.status, o.branch, o.customer_id,
       greatest(o.updated_at, i.updated_at) as updated_at,
       row_number() over (partition by i.order_id order by i.id) as line_no
from public.order_items i
join public.orders o on o.id = i.order_id;

create or replace view omnispace_api.v_order_lines as
select omnispace_api.ms(x.updated_at) as source_updated_at,
       x.item_id::text as record_key,
       jsonb_build_object(
         'source_order_id',      x.order_no,
         'source_order_line_id', x.item_id::text,
         'line_no',              x.line_no,
         'order_ts',             omnispace_api.iso(omnispace_api.day_start(x.order_date)),
         'order_status',         m.order_status,
         'source_status',        x.status,
         'channel_type',         null,                -- D3: no online/walk-in field in source
         'platform', null, 'region', null, 'province', null, 'city', null,
         'payment_method',       null,                -- "Paid" is a status; no method is stored
         'customer_ref',         x.customer_id::text, -- opaque id only, never name or email
         'source_product_id',    coalesce(x.product_id::text, (select value from omnispace_api.config where key='deleted_product_id')),
         'quantity',             x.quantity,
         'unit_price',           omnispace_api.money(x.unit_price),
         'discount_basis',       'not_tracked',       -- vouchers are not linked to orders: 0.00 means unknown
         'discount_amount',      '0.00',
         'tax_amount',           '0.00',              -- NOT TRACKED (D4)
         'shipping_fee',         '0.00',              -- NOT TRACKED (D4)
         'unit_cost',            null,                -- NOT TRACKED (D6): source has no cost
         'cost_basis',           'not_tracked',
         'currency_code',        (select value from omnispace_api.config where key = 'currency_code'),
         'source_updated_at',    omnispace_api.iso(x.updated_at),
         'product_identity',     case when x.product_id is null then 'deleted_or_unknown' else 'known' end,
         'item_name',            x.item_name,         -- extra field: name recorded on the line
         'branch',               x.branch             -- extra field: fulfilling branch, may be null
       ) as record
from omnispace_api.v_line_base x
join omnispace_api.status_map m on m.source_status = x.status;

-- ---------- products ----------
create or replace view omnispace_api.v_products as
select omnispace_api.ms(p.updated_at) as source_updated_at,
       p.id::text as record_key,
       jsonb_build_object(
         'source_product_id', p.id::text,
         'sku',               null,
         'product_name',      p.name,
         'category',          p.category,
         'subcategory',       p.group_name,   -- artist or group; Task 3 confirms the hierarchy
         'brand',             null,
         'supplier',          p.supplier,     -- extra field
         'list_price',        omnispace_api.money(p.price),
         'unit_cost',         null,
         'cost_basis',        'not_tracked',
         'is_active',         true,           -- source has no active flag; deleted products vanish
         'source_updated_at', omnispace_api.iso(p.updated_at)
       ) as record
from public.products p;

-- ---------- control totals (per Manila order date; Completed lines) ----------
create or replace view omnispace_api.v_control_totals as
select omnispace_api.ms(max(b.updated_at)) as source_updated_at,
       b.order_date::text as record_key,
       jsonb_build_object(
         'control_date',      b.order_date::text,
         'order_lines',       count(*) filter (where m.order_status = 'Completed'),
         'net_sales',         omnispace_api.money(coalesce(sum(b.gross_c) filter (where m.order_status = 'Completed'), 0) / 100.0),
         'source_updated_at', omnispace_api.iso(max(b.updated_at))
       ) as record
from omnispace_api.v_line_base b
left join omnispace_api.status_map m on m.source_status = b.status
group by b.order_date;

-- ---------- not supported by this source (declared false in meta) ----------
create or replace view omnispace_api.v_returns as
  select null::timestamptz as source_updated_at, null::text as record_key, null::jsonb as record where false;
create or replace view omnispace_api.v_expenses as
  select null::timestamptz as source_updated_at, null::text as record_key, null::jsonb as record where false;
create or replace view omnispace_api.v_targets as
  select null::timestamptz as source_updated_at, null::text as record_key, null::jsonb as record where false;

-- ---------- diagnostics ----------
create or replace view omnispace_api.v_withheld as
select 'order_lines'::text as entity, x.item_id::text as record_key, x.order_no as reference,
       'UNMAPPED_STATUS:' || x.status as reason, x.gross_c / 100.0 as net_amount
from omnispace_api.v_line_base x
left join omnispace_api.status_map m on m.source_status = x.status
where m.order_status is null;

-- ---------- the API ----------
create or replace function omnispace_api.meta() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'organization_code',    (select value from omnispace_api.config where key = 'organization_code'),
    'contract_version',     '1.3',
    'timezone',             'Asia/Manila',
    'currency_code',        (select value from omnispace_api.config where key = 'currency_code'),
    'order_time_precision', 'date',
    'tax_basis',            'not_tracked',
    'supports', jsonb_build_object('returns', false, 'expenses', false, 'targets', false,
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
