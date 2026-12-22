-- Local test of patch 051 (ZPU) on stand-in objects (PostgreSQL 16+). Never a real project.
--   createdb zpu050 && psql -v ON_ERROR_STOP=1 -d zpu050 -f test_051.sql
\set ON_ERROR_STOP 1
set client_min_messages = warning;
do $$ begin create role anon nologin; exception when duplicate_object then null; end $$;
do $$ begin create role authenticated nologin; exception when duplicate_object then null; end $$;
create schema omnispace_api;
create function omnispace_api.ms(ts timestamptz) returns timestamptz language sql immutable as $$ select date_trunc('milliseconds', ts) $$;
create function omnispace_api.iso(ts timestamptz) returns text language sql immutable as $$ select to_char(ts at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"') $$;
create function omnispace_api.money(v numeric) returns text language sql immutable as $$ select to_char(v, 'FM999999990.00') $$;
create function omnispace_api.cost_ex(v numeric) returns numeric language sql immutable as $$ select v $$;
create function omnispace_api.payment_method(p text) returns text language sql immutable as $$ select p $$;
create function omnispace_api.placeholder_product(b boolean) returns text language sql immutable as $$ select 'UNKNOWN' $$;
create function omnispace_api.label_for(n bigint) returns text language sql immutable as $$ select 'real' $$;
create function omnispace_api.label_stamp() returns timestamptz language sql immutable as $$ select '2026-01-01'::timestamptz $$;
create table omnispace_api.status_map (source_status text primary key, order_status text);
insert into omnispace_api.status_map values ('Delivered', 'Completed');
create table omnispace_api.deleted_row (table_name text, row_key text, info jsonb, deleted_at timestamptz);
create table omnispace_api.v_line_calc (line_id bigint, order_no bigint, line_no int, qty int, unit_price numeric, unit_cost numeric,
  product_id bigint, product_known boolean, is_build boolean, order_ts timestamptz, status text, pay text, excluded boolean,
  is_sample boolean, unit_ex numeric, tax numeric, cost_basis text, stamp timestamptz);
create table public.order_items (id bigint);
create table public.orders (no bigint primary key, user_id uuid, customer text, email text, phone text, address text);
insert into public.orders values (1, '11111111-1111-1111-1111-111111111111', 'Ernelaine Sy', 'e@example.test', '09171234567', '12 Rizal St'),
  (2, null, null, null, null, null);
insert into omnispace_api.v_line_calc values
 (101, 1, 1, 1, 1000, 800, 7, true, false, now(), 'Delivered', 'GCash', false, false, 892.86, 107.14, 'standard', now()),
 (102, 2, 1, 1, 1000, 800, 7, true, false, now(), 'Delivered', 'Cash', false, false, 892.86, 107.14, 'standard', now());
insert into omnispace_api.deleted_row values ('order_items', '999', '{"order_no": "1", "product_id": "7"}', now());

update public.orders set address = '12 Rizal St, Barangay Patag, Silay City' where no = 1;
insert into public.orders values (5, '44444444-4444-4444-4444-444444444444', 'Bo Lim', null, null, '5 Silay St, Barangay Taculing, Bacolod City');
insert into omnispace_api.v_line_calc select 105, 5, 1, 1, 1000, 800, 7, true, false, now(), 'Delivered', 'GCash', false, false, 892.86, 107.14, 'standard', now();
insert into public.orders values (3, '22222222-2222-2222-2222-222222222222', 'Jo Cruz', null, null, 'hda matagoy new housing barangay rizal silay city');
insert into public.orders values (4, '33333333-3333-3333-3333-333333333333', 'Al Reyes', null, null, 'Purok 5, Barangay X, Kabankalan');
insert into omnispace_api.v_line_calc select 103, 3, 1, 1, 1000, 800, 7, true, false, now(), 'Delivered', 'GCash', false, false, 892.86, 107.14, 'standard', now();
insert into omnispace_api.v_line_calc select 104, 4, 1, 1, 1000, 800, 7, true, false, now(), 'Delivered', 'GCash', false, false, 892.86, 107.14, 'standard', now();
\o /dev/null
\i ../050_zpu_customer_ref_and_masked_names.sql
\o
create temp table before as select record_key, record from omnispace_api.v_order_lines;
\i ../051_zpu_customer_city_province.sql
create temp table after as select record_key, record from omnispace_api.v_order_lines;
create temp table checks (n int, name text, ok boolean);
insert into checks values
 (1, 'city read from the address, province Negros Occidental', (select record->>'city' = 'Silay City' and record->>'province' = 'Negros Occidental' from after where record_key = '101')),
 (2, 'messy lower-case address still gives Silay City', (select record->>'city' = 'Silay City' from after where record_key = '103')),
 (3, 'an address without one of the three cities sends no place', (select record->>'city' is null and record->>'province' is null from after where record_key = '104')),
 (4, 'no address sends no place', (select record->>'city' is null from after where record_key = '102')),
 (9, 'a street named after another city still gives the address''s own city', (select record->>'city' = 'Bacolod City' from after where record_key = '105')),
 (5, 'street and barangay never leave', not exists (select 1 from after where record::text ~* 'rizal|patag|matagoy|purok')),
 (6, 'same rows, every other key unchanged', (select count(*) from before) = (select count(*) from after)
      and not exists (select 1 from before b join after a using (record_key) where (b.record - 'city' - 'province') <> (a.record - 'city' - 'province')));
\i ../051_zpu_customer_city_province_rollback.sql
insert into checks values
 (7, 'rollback restores the 050 view exactly', not exists (select * from before except select record_key, record from omnispace_api.v_order_lines)),
 (8, 'rollback drops place_name', to_regprocedure('omnispace_api.place_name(text)') is null);
select n, name, ok from checks where not ok;
select case when bool_and(ok) and count(*) = 9 then 'ZPU_051_PASSED (' || count(*) || ' checks)' else 'ZPU_051_FAILED' end from checks;
