-- Local test of patch 051 (ProGear) on stand-in objects (PostgreSQL 16+). Never a real project.
--   createdb psg050 && psql -v ON_ERROR_STOP=1 -d psg050 -f test_051.sql
-- v_line_calc is a stand-in table with only the columns the order-lines view reads. Installs the view as it was on
-- 22 Dec 2026 (from the rollback file), applies 050, checks what is sent, then undoes it.
\set ON_ERROR_STOP 1
set client_min_messages = warning;
do $$ begin create role anon nologin; exception when duplicate_object then null; end $$;
do $$ begin create role authenticated nologin; exception when duplicate_object then null; end $$;
create schema omnispace_api;
create function omnispace_api.ms(ts timestamptz) returns timestamptz language sql immutable as $$ select date_trunc('milliseconds', ts) $$;
create function omnispace_api.iso(ts timestamptz) returns text language sql immutable as $$ select to_char(ts at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"') $$;
create function omnispace_api.money_c(c numeric) returns text language sql immutable as $$ select to_char(c / 100.0, 'FM999999999990.00') $$;
create function omnispace_api.ok_id(t text) returns boolean language sql immutable as $$ select t ~ '^[A-Za-z0-9-]+$' $$;
create table omnispace_api.status_map (source_status text primary key, order_status text);
insert into omnispace_api.status_map values ('Completed', 'Completed');
create table omnispace_api.v_line_calc (stamp timestamptz, sale_item_id bigint, order_number text, line_no int, order_date timestamptz,
  status text, sales_channel text, payment_method text, customer_id bigint, variant_id bigint, variant_known boolean, quantity int,
  unit_c numeric, discount_c numeric, tax_line_c numeric, shipping_c numeric, unit_cost numeric, disc_refused boolean, tax_refused boolean);
create table public.customers (id bigint primary key, full_name text, email text, phone text, address text);
insert into public.customers values (3, 'Ernelaine Sy', 'e@example.test', '09171234567', '12 Rizal St'), (4, null, null, null, null);
insert into omnispace_api.v_line_calc values
 (now(), 101, 'PG-1001', 1, now(), 'Completed', 'Online', 'GCash', 3, 7, true, 1, 10000, 0, 1200, 0, 50, false, false),
 (now(), 102, 'PG-1002', 1, now(), 'Completed', 'Walk-in', 'Cash', null, 7, true, 1, 10000, 0, 1200, 0, null, false, false),
 (now(), 103, 'PG-1003', 1, now(), 'Completed', 'Walk-in', 'Cash', 4, 7, true, 1, 10000, 0, 1200, 0, null, false, false),
 (now(), 104, 'PG-OPS-SALE-1', 1, now(), 'Completed', 'Walk-in', 'Cash', 3, 7, true, 1, 10000, 0, 1200, 0, null, false, false);

create table public.sales (order_number text primary key, fulfillment_method text, shipping_address text);
insert into public.sales values ('PG-1001','Delivery','12 Rizal St, Bacolod City, Negros Occidental'), ('PG-1002','Click & Collect',null), ('PG-1003','Delivery','Historical seed address - not for dispatch'), ('PG-OPS-SALE-1','Delivery','1 A St, Bacolod City, Negros Occidental');
\o /dev/null
\i ../050_progear_masked_customer_names.sql
\o
create temp table before as select record_key, record from omnispace_api.v_order_lines;
\i ../051_progear_customer_city_province.sql
create temp table after as select record_key, record from omnispace_api.v_order_lines;
create temp table checks (n int, name text, ok boolean);
insert into checks values
 (1, 'city and province from a three-part delivery address', (select record->>'city' = 'Bacolod City' and record->>'province' = 'Negros Occidental' from after where record_key = '101')),
 (2, 'pickup sends no place', (select record->>'city' is null and record->>'province' is null from after where record_key = '102')),
 (3, 'a seed address sends no place', (select record->>'city' is null and record->>'province' is null from after where record_key = '103')),
 (4, 'the street never leaves', not exists (select 1 from after where record::text ~* 'rizal')),
 (5, 'same rows, every other key unchanged', (select count(*) from before) = (select count(*) from after)
      and not exists (select 1 from before b join after a using (record_key) where (b.record - 'city' - 'province') <> (a.record - 'city' - 'province')));
\i ../051_progear_customer_city_province_rollback.sql
insert into checks values
 (6, 'rollback restores the 050 view exactly', not exists (select * from before except select record_key, record from omnispace_api.v_order_lines)),
 (7, 'rollback drops place_name', to_regprocedure('omnispace_api.place_name(text)') is null);
select n, name, ok from checks where not ok;
select case when bool_and(ok) and count(*) = 7 then 'PROGEAR_051_PASSED (' || count(*) || ' checks)' else 'PROGEAR_051_FAILED' end from checks;
