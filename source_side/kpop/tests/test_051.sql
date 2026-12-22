-- Local test of patch 051 (KpopHAVEN) on stand-in objects (PostgreSQL 16+). Never a real project.
--   createdb kpop050 && psql -v ON_ERROR_STOP=1 -d kpop050 -f test_051.sql
-- v_line_calc and v_line_vat are stand-in tables holding only the columns the order-lines view reads. Installs the
-- view as it was on 22 Dec 2026 (from the rollback file), applies 050, checks what is sent, then undoes it.
\set ON_ERROR_STOP 1
set client_min_messages = warning;
do $$ begin create role anon nologin; exception when duplicate_object then null; end $$;
do $$ begin create role authenticated nologin; exception when duplicate_object then null; end $$;
create schema omnispace_api;
create function omnispace_api.ms(ts timestamptz) returns timestamptz language sql immutable as $$ select date_trunc('milliseconds', ts) $$;
create function omnispace_api.iso(ts timestamptz) returns text language sql immutable as $$ select to_char(ts at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"') $$;
create function omnispace_api.money_c(c numeric) returns text language sql immutable as $$ select to_char(c / 100.0, 'FM999999999990.00') $$;
create function omnispace_api.line_key(a uuid, b uuid) returns text language sql immutable as $$ select a::text || ':' || b::text $$;
create function omnispace_api.payment_label(m text) returns text language sql immutable as $$ select m $$;
create table omnispace_api.status_map (source_status text primary key, order_status text);
insert into omnispace_api.status_map values ('completed', 'Completed');
create table omnispace_api.deleted_row (table_name text, row_key text, deleted_at timestamptz);
create table omnispace_api.v_line_calc (order_id uuid, variant_id uuid, line_key text, line_no int, placed_at timestamptz,
  fulfillment text, walk_in boolean, quantity int, shipping_c numeric, report_origin text, eligible boolean, disc_refused boolean);
create table omnispace_api.v_line_vat (order_id uuid, variant_id uuid, stamp timestamptz, unit_ex_c numeric, disc_ex_c numeric, tax_c numeric);
create table public.payments (order_id uuid, method text);
create table public.order_items (order_id uuid, variant_id uuid);
create table public.customers (id uuid primary key, display_name text not null, email text, phone text);
create table public.orders (id uuid primary key, customer_id uuid);
insert into public.customers values ('11111111-1111-1111-1111-111111111111', 'Ernelaine Sy', 'e@example.test', '09171234567'),
  ('22222222-2222-2222-2222-222222222222', '  jose   dela cruz  ', null, null),
  ('33333333-3333-3333-3333-333333333333', '123 456', null, null);
insert into public.orders values ('a0000000-0000-0000-0000-000000000001', '11111111-1111-1111-1111-111111111111'),
  ('a0000000-0000-0000-0000-000000000002', '22222222-2222-2222-2222-222222222222'),
  ('a0000000-0000-0000-0000-000000000003', null),
  ('a0000000-0000-0000-0000-000000000004', '33333333-3333-3333-3333-333333333333');
insert into omnispace_api.v_line_calc
select o.id, 'b0000000-0000-0000-0000-000000000001', 'L' || right(o.id::text, 1), 1, now(), 'completed', false, 1, 0, 'production', true, false
  from public.orders o;
insert into omnispace_api.v_line_vat select order_id, variant_id, now(), 10000, 0, 1200 from omnispace_api.v_line_calc;
insert into omnispace_api.deleted_row values ('order_items', 'a0000000-0000-0000-0000-000000000009:b0000000-0000-0000-0000-000000000001', now());

-- the view as it is today: take the definition from the rollback file, minus its drop of mask_name
alter table public.orders add column method text, add column destination_snapshot jsonb;
update public.orders set method = 'delivery', destination_snapshot = '{"city": "Bacolod", "province": "Negros Occidental", "street": "12 Rizal St", "phone": "09171234567"}' where id = 'a0000000-0000-0000-0000-000000000001';
update public.orders set method = 'pickup', destination_snapshot = '{"branch": "Main"}' where id = 'a0000000-0000-0000-0000-000000000002';
update public.orders set method = 'delivery', destination_snapshot = '{"city": "123 Street", "province": "Negros Occidental"}' where id = 'a0000000-0000-0000-0000-000000000004';
\o /dev/null
\i ../050_kpop_customer_ref_and_masked_names.sql
\o
create temp table before as select record_key, record from omnispace_api.v_order_lines;
\i ../051_kpop_customer_city_province.sql
create temp table after as select record_key, record from omnispace_api.v_order_lines;
create temp table checks (n int, name text, ok boolean);
insert into checks values
 (1, 'delivery sends city and province, Bacolod as Bacolod City', (select record->>'city' = 'Bacolod City' and record->>'province' = 'Negros Occidental' from after where record_key = 'L1')),
 (2, 'pickup sends no place', (select record->>'city' is null and record->>'province' is null from after where record_key = 'L2')),
 (3, 'a city with digits is refused', (select record->>'city' is null from after where record_key = 'L4')),
 (4, 'street and phone never leave', not exists (select 1 from after where record::text ~* 'rizal|0917')),
 (5, 'same rows, every other key unchanged', (select count(*) from before) = (select count(*) from after)
      and not exists (select 1 from before b join after a using (record_key) where (b.record - 'city' - 'province') <> (a.record - 'city' - 'province')));
\i ../051_kpop_customer_city_province_rollback.sql
insert into checks values
 (6, 'rollback restores the 050 view exactly', not exists (select * from before except select record_key, record from omnispace_api.v_order_lines)),
 (7, 'rollback drops place_name', to_regprocedure('omnispace_api.place_name(text)') is null);
select n, name, ok from checks where not ok;
select case when bool_and(ok) and count(*) = 7 then 'KPOP_051_PASSED (' || count(*) || ' checks)' else 'KPOP_051_FAILED' end from checks;
