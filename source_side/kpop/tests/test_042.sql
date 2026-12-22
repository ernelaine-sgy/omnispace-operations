-- Local test of patch 042 on a minimal copy of the KpopHAVEN store's objects (PostgreSQL 16+).
--   createdb kpop042 && psql -v ON_ERROR_STOP=1 -d kpop042 -f test_042.sql
-- Same store objects and orders as test_041, plus the store's v_order_lines and v_control_totals as they were on
-- 22 Dec 2026. Applies 041, then 042, checks the VAT split, then rolls 042 back.
\set ON_ERROR_STOP 1
set client_min_messages = warning;
create schema omnispace_api;
create schema kph_private;
create table kph_private.internal_demo_orders (id uuid primary key);
create table omnispace_api.config (key text primary key, value text not null);
insert into omnispace_api.config values ('organization_code', 'KPOP'), ('currency_code', 'PHP');
create table omnispace_api.deleted_row (table_name text, row_key text, deleted_at timestamptz default now());
create table omnispace_api.status_map (source_status text primary key, order_status text not null);
insert into omnispace_api.status_map values ('placed','Pending'), ('processing','Processing'), ('shipped','Processing'),
  ('completed','Completed'), ('cancelled','Cancelled');
create function omnispace_api.ms(ts timestamptz) returns timestamptz language sql immutable set search_path to ''
  as $$ select date_trunc('milliseconds', ts) $$;
create function omnispace_api.iso(ts timestamptz) returns text language sql immutable set search_path to ''
  as $$ select to_char(date_trunc('milliseconds', ts) at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"') $$;
create function omnispace_api.money_c(c numeric) returns text language sql immutable set search_path to ''
  as $$ select to_char(c / 100.0, 'FM999999999990.00') $$;
create function omnispace_api.line_key(p_order uuid, p_variant uuid) returns text language sql immutable set search_path to ''
  as $$ select rtrim(translate(encode(uuid_send(p_order) || uuid_send(p_variant), 'base64'), '+/', '-_'), '=') $$;

create table public.orders (id uuid primary key, fulfillment text, walk_in boolean, report_origin text, placed_at timestamptz,
  discount_centavos int, shipping_centavos int, total_centavos int, omnispace_updated_at timestamptz default now());
create table public.order_items (order_id uuid, variant_id uuid, quantity int, unit_price_centavos int,
  omnispace_updated_at timestamptz default now(), primary key (order_id, variant_id));
create table public.payments (id uuid primary key, order_id uuid, method text);
create table public.payment_events (id uuid primary key, payment_id uuid);
create table public.refunds (id uuid primary key, payment_event_id uuid, amount_centavos int, reason text, state text,
  created_at timestamptz, completed_at timestamptz, omnispace_updated_at timestamptz default now());

-- v_line_calc exactly as in the store
create view omnispace_api.v_line_calc as
 WITH l AS (
   SELECT i.order_id, i.variant_id, i.quantity, i.unit_price_centavos,
          ((i.quantity)::numeric * (i.unit_price_centavos)::numeric) AS gross_c,
          o.placed_at, (o.fulfillment)::text AS fulfillment, o.walk_in, o.report_origin,
          (o.discount_centavos)::numeric AS disc_c, (o.shipping_centavos)::numeric AS ship_c,
          ((o.report_origin = ANY (ARRAY['production'::text, 'approved_import'::text]))
            AND (NOT (EXISTS (SELECT 1 FROM kph_private.internal_demo_orders d WHERE (d.id = o.id))))) AS eligible,
          GREATEST(o.omnispace_updated_at, max(i.omnispace_updated_at) OVER w, dl.deleted_at) AS stamp,
          row_number() OVER (PARTITION BY i.order_id ORDER BY i.variant_id) AS line_no,
          sum(((i.quantity)::numeric * (i.unit_price_centavos)::numeric)) OVER w AS base_gross,
          sum((i.quantity)::numeric) OVER w AS base_qty
     FROM ((order_items i JOIN orders o ON ((o.id = i.order_id)))
       LEFT JOIN (SELECT split_part(d.row_key, ':'::text, 1) AS order_id, max(d.deleted_at) AS deleted_at
                    FROM omnispace_api.deleted_row d WHERE (d.table_name = 'order_items'::text)
                   GROUP BY (split_part(d.row_key, ':'::text, 1))) dl ON ((dl.order_id = (o.id)::text)))
   WINDOW w AS (PARTITION BY i.order_id)
 ), s AS (
   SELECT l.*,
          ((l.disc_c > (0)::numeric) AND ((l.base_gross = (0)::numeric) OR (l.disc_c > l.base_gross))) AS disc_refused,
          CASE WHEN ((l.disc_c = (0)::numeric) OR (l.base_gross = (0)::numeric) OR (l.disc_c > l.base_gross)) THEN (0)::numeric
               ELSE div((l.disc_c * l.gross_c), l.base_gross) END AS d_floor,
          CASE WHEN ((l.disc_c = (0)::numeric) OR (l.base_gross = (0)::numeric) OR (l.disc_c > l.base_gross)) THEN (0)::numeric
               ELSE mod((l.disc_c * l.gross_c), l.base_gross) END AS d_rem,
          CASE WHEN (l.ship_c = (0)::numeric) THEN (0)::numeric
               WHEN (l.base_gross > (0)::numeric) THEN div((l.ship_c * l.gross_c), l.base_gross)
               ELSE div((l.ship_c * (l.quantity)::numeric), l.base_qty) END AS s_floor,
          CASE WHEN (l.ship_c = (0)::numeric) THEN (0)::numeric
               WHEN (l.base_gross > (0)::numeric) THEN mod((l.ship_c * l.gross_c), l.base_gross)
               ELSE mod((l.ship_c * (l.quantity)::numeric), l.base_qty) END AS s_rem
     FROM l
 ), r AS (
   SELECT s.*,
          CASE WHEN s.disc_refused THEN (0)::numeric ELSE (s.disc_c - sum(s.d_floor) OVER (PARTITION BY s.order_id)) END AS d_left,
          row_number() OVER (PARTITION BY s.order_id ORDER BY s.d_rem DESC, s.line_no) AS d_rank,
          (s.ship_c - sum(s.s_floor) OVER (PARTITION BY s.order_id)) AS s_left,
          row_number() OVER (PARTITION BY s.order_id ORDER BY s.s_rem DESC, s.line_no) AS s_rank
     FROM s
 )
 SELECT order_id, variant_id, omnispace_api.line_key(order_id, variant_id) AS line_key, line_no, quantity, unit_price_centavos,
        gross_c, placed_at, fulfillment, walk_in, report_origin, eligible, stamp, disc_c, ship_c, base_gross, disc_refused,
        CASE WHEN disc_refused THEN NULL::numeric
             ELSE (d_floor + (CASE WHEN ((d_rank)::numeric <= d_left) THEN 1 ELSE 0 END)::numeric) END AS discount_c,
        (s_floor + (CASE WHEN ((s_rank)::numeric <= s_left) THEN 1 ELSE 0 END)::numeric) AS shipping_c
   FROM r;

-- the store's get_page, trimmed to the parts this test uses (same query and paging)
create function omnispace_api.get_page(p_entity text, p_updated_since text, p_after_key text default null,
  p_updated_until text default null, p_limit integer default 500) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_view text; v_data jsonb := '[]'; v_count int := 0; v_next jsonb; v_last_t text; v_last_k text; r record;
  v_until timestamptz := coalesce(p_updated_until::timestamptz, now() + interval '1 day');
begin
  v_view := case p_entity when 'returns' then 'v_returns' end;
  for r in execute format('select source_updated_at, record_key, record from omnispace_api.%I
      where source_updated_at <= $3 and case when $2 is null then source_updated_at >= $1
        else (source_updated_at, record_key collate "C") > ($1, $2 collate "C") end
      order by source_updated_at, record_key collate "C" limit $4 + 1', v_view)
    using p_updated_since::timestamptz, p_after_key, v_until, p_limit
  loop
    if v_count = p_limit then v_next := jsonb_build_object('updated_at', v_last_t, 'key', v_last_k); exit; end if;
    v_data := v_data || jsonb_build_array(r.record); v_count := v_count + 1;
    v_last_t := omnispace_api.iso(r.source_updated_at); v_last_k := r.record_key;
  end loop;
  return jsonb_build_object('count', v_count, 'next', v_next, 'data', v_data);
end $$;

create function omnispace_api.payment_label(m text) returns text language sql immutable set search_path to ''
  as $$ select case m when 'gcash' then 'GCash' when 'maya' then 'Maya' when 'bank_transfer' then 'Bank transfer'
                     when 'cod' then 'COD' when 'cash_pickup' then 'Cash on pickup' end $$;
create function omnispace_api.manila_date(ts timestamptz) returns date language sql immutable set search_path to ''
  as $$ select (ts at time zone 'Asia/Manila')::date $$;
-- the store's views and meta() before the patch
\i ../041_kpop_returns_from_refunds_rollback.sql

-- Orders (o1..o5), each with lines; o1 has a discount and shipping.
insert into public.orders values
  ('00000000-0000-0000-0000-0000000000a1', 'completed', false, 'approved_import', '2024-01-10', 100, 150, 4050),  -- 2x1000 + 1x2000 - 100 + 150
  ('00000000-0000-0000-0000-0000000000a2', 'completed', true,  'approved_import', '2024-02-10', 0, 0, 500),
  ('00000000-0000-0000-0000-0000000000a3', 'completed', false, 'approved_import', '2024-03-10', 0, 0, 3000),       -- partial refund
  ('00000000-0000-0000-0000-0000000000a4', 'shipped',   false, 'approved_import', '2024-04-10', 0, 0, 700),        -- not completed
  ('00000000-0000-0000-0000-0000000000a5', 'completed', false, 'approved_import', '2024-05-10', 0, 0, 900);        -- refund pending
insert into public.order_items (order_id, variant_id, quantity, unit_price_centavos) values
  ('00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-0000000000c1', 2, 1000),
  ('00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-0000000000c2', 1, 2000),
  ('00000000-0000-0000-0000-0000000000a2', '00000000-0000-0000-0000-0000000000c1', 1, 500),
  ('00000000-0000-0000-0000-0000000000a3', '00000000-0000-0000-0000-0000000000c2', 3, 1000),
  ('00000000-0000-0000-0000-0000000000a4', '00000000-0000-0000-0000-0000000000c1', 1, 700),
  ('00000000-0000-0000-0000-0000000000a5', '00000000-0000-0000-0000-0000000000c1', 1, 900);
insert into public.payments select ('00000000-0000-0000-0001-' || right(id::text, 12))::uuid, id, 'gcash' from public.orders;
insert into public.payment_events select ('00000000-0000-0000-0002-' || right(id::text, 12))::uuid, id from public.payments;
insert into public.refunds (id, payment_event_id, amount_centavos, reason, state, created_at, completed_at) values
  ('00000000-0000-0000-0003-000000000001', '00000000-0000-0000-0002-0000000000a1', 4050, 'Customer return', 'completed', '2024-01-20', '2024-01-21'),
  ('00000000-0000-0000-0003-000000000002', '00000000-0000-0000-0002-0000000000a2', 500,  'Customer return', 'completed', '2024-02-20', null),
  ('00000000-0000-0000-0003-000000000003', '00000000-0000-0000-0002-0000000000a3', 1000, 'Customer return', 'completed', '2024-03-20', '2024-03-20'),
  ('00000000-0000-0000-0003-000000000004', '00000000-0000-0000-0002-0000000000a4', 700,  'Customer return', 'completed', '2024-04-20', '2024-04-20'),
  ('00000000-0000-0000-0003-000000000005', '00000000-0000-0000-0002-0000000000a5', 900,  'Customer return', 'requested', '2024-05-20', null);


-- The store's v_order_lines and v_control_totals before 042 (patch 041 does not touch them).
create view omnispace_api.v_order_lines as
 SELECT omnispace_api.ms(c.stamp) AS source_updated_at, c.line_key AS record_key,
    jsonb_build_object('source_order_id', (c.order_id)::text, 'source_order_line_id', c.line_key, 'line_no', c.line_no,
      'order_ts', omnispace_api.iso(c.placed_at), 'order_status', m.order_status, 'quantity', c.quantity,
      'unit_price', omnispace_api.money_c((c.unit_price_centavos)::numeric), 'discount_amount', omnispace_api.money_c(c.discount_c),
      'tax_amount', '0.00', 'shipping_fee', omnispace_api.money_c(c.shipping_c), 'is_deleted', false) AS record
   FROM omnispace_api.v_line_calc c JOIN omnispace_api.status_map m ON m.source_status = c.fulfillment
  WHERE c.eligible AND NOT c.disc_refused;
create view omnispace_api.v_control_totals as
 select null::timestamptz as source_updated_at, null::text as record_key, null::jsonb as record where false;

\i ../041_kpop_returns_from_refunds.sql
do $$ begin
  if (select record ->> 'unit_price' from omnispace_api.v_order_lines where record ->> 'source_order_id' = '00000000-0000-0000-0000-0000000000a2') <> '5.00' then
    raise exception 'FAIL before 042: price should include VAT';
  end if;
  raise notice 'PASS  before 042 prices include VAT and tax is 0';
end $$;

\i ../042_kpop_sales_without_vat.sql

do $$
declare r jsonb; ex numeric; tx numeric; n_bad int;
begin
  if omnispace_api.meta() ->> 'tax_basis' <> 'inclusive' or omnispace_api.meta() ->> 'tax_rate' <> '0.12' then
    raise exception 'FAIL: meta tax_basis / tax_rate';
  end if;
  raise notice 'PASS  meta says tax_basis inclusive with tax_rate 0.12, the same as ZPU (the contract needs both)';

  select record into r from omnispace_api.v_order_lines where record ->> 'source_order_id' = '00000000-0000-0000-0000-0000000000a2';
  -- 500 centavos incl VAT -> 446 + 54
  if r ->> 'unit_price' <> '4.46' or r ->> 'tax_amount' <> '0.54' then raise exception 'FAIL: line split %', r; end if;
  raise notice 'PASS  a 5.00 line becomes 4.46 without VAT plus 0.54 VAT';

  select count(*) into n_bad
    from omnispace_api.v_order_lines o join omnispace_api.v_line_calc c on c.line_key = o.record_key
   where round(((o.record ->> 'quantity')::int * (o.record ->> 'unit_price')::numeric - (o.record ->> 'discount_amount')::numeric
               + (o.record ->> 'tax_amount')::numeric) * 100) <> c.gross_c - c.discount_c;
  if n_bad <> 0 then raise exception 'FAIL: % lines do not add back', n_bad; end if;
  raise notice 'PASS  on every line, price without VAT plus VAT adds back to what the customer paid';

  select sum((record ->> 'tax_amount')::numeric), sum((record ->> 'quantity')::int * (record ->> 'unit_price')::numeric - (record ->> 'discount_amount')::numeric)
    into tx, ex from omnispace_api.v_order_lines;
  if abs(tx / ex - 0.12) > 0.005 then raise exception 'FAIL: VAT share % ', tx / ex; end if;
  raise notice 'PASS  VAT is about 12%% of sales without VAT (%)', round(tx / ex, 4);

  select record into r from omnispace_api.v_returns
   where record ->> 'source_order_line_id' = omnispace_api.line_key('00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-0000000000c1');
  -- line 2 x 1000 less 50 discount = 1950 incl VAT: 2 x 893 - 45 = 1741 without VAT, 209 VAT
  if r ->> 'refund_amount' <> '17.41' or r ->> 'tax_refunded' <> '2.09' then raise exception 'FAIL: return split %', r; end if;
  raise notice 'PASS  a return refunds the line without VAT and sends its VAT as tax refunded (17.41 + 2.09)';

  if (select count(*) from omnispace_api.v_returns where not (record ->> 'is_deleted')::boolean) <> 3
     or (select count(*) from omnispace_api.v_withheld where entity = 'returns') <> 2 then
    raise exception 'FAIL: returns sent or withheld changed';
  end if;
  raise notice 'PASS  the same returns are sent and withheld as after 041';

  if exists (select 1 from omnispace_api.v_order_lines where (record ->> 'is_deleted')::boolean is false
               and source_updated_at < date_trunc('milliseconds', (select value::timestamptz from omnispace_api.config where key = 'vat_published_at')))
     or exists (select 1 from omnispace_api.v_returns
               where source_updated_at < date_trunc('milliseconds', (select value::timestamptz from omnispace_api.config where key = 'vat_published_at'))) then
    raise exception 'FAIL: not re-stamped';
  end if;
  raise notice 'PASS  every sale line and return is stamped at or after the patch, so the next sync reloads them';

  if (select record ->> 'net_sales' from omnispace_api.v_control_totals where record_key = '2024-01-10') <> '34.82' then
    raise exception 'FAIL: control total %', (select record from omnispace_api.v_control_totals where record_key = '2024-01-10');
  end if;
  raise notice 'PASS  control totals add up the lines without VAT (17.41 + 17.41 = 34.82)';
end $$;

\i ../042_kpop_sales_without_vat_rollback.sql
do $$ begin
  if (select record ->> 'unit_price' from omnispace_api.v_order_lines where record ->> 'source_order_id' = '00000000-0000-0000-0000-0000000000a2') <> '5.00'
     or (select record ->> 'tax_refunded' from omnispace_api.v_returns limit 1) <> '0.00'
     or omnispace_api.meta() ->> 'tax_basis' <> 'not_tracked'
     or to_regclass('omnispace_api.v_line_vat') is not null
     or (select record ->> 'net_sales' from omnispace_api.v_control_totals where record_key = '2024-01-10') <> '39.00' then
    raise exception 'FAIL rollback';
  end if;
  raise notice 'PASS  the rollback puts VAT back inside prices, re-stamped for the next sync';
end $$;
\echo 'PATCH 042: ALL CHECKS PASSED'
