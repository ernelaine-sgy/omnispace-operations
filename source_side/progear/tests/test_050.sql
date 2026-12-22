-- Local test of patch 050 (ProGear) on stand-in objects (PostgreSQL 16+). Never a real project.
--   createdb psg050 && psql -v ON_ERROR_STOP=1 -d psg050 -f test_050.sql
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

\o /dev/null
\i ../050_progear_masked_customer_names_rollback.sql
\o
create temp table before as select record_key, record from omnispace_api.v_order_lines;
\i ../050_progear_masked_customer_names.sql
create temp table after as select record_key, record from omnispace_api.v_order_lines;
create temp table checks (n int, name text, ok boolean);
insert into checks values
 (1, 'same rows before and after (history sales still left out)', (select count(*) from before) = 3
      and (select count(*) from after) = 3 and not exists (select record_key from before except select record_key from after)),
 (2, 'masked name sent', (select record ->> 'customer_name_masked' from after where record_key = '101') = 'E******** S*'),
 (3, 'no customer: no name', (select record ->> 'customer_name_masked' is null from after where record_key = '102')),
 (4, 'customer with no name: no name', (select record ->> 'customer_name_masked' is null from after where record_key = '103')),
 (5, 'customer code unchanged', (select record ->> 'customer_ref' from after where record_key = '101') = 'PSG-CUST-3'),
 (6, 'no real name, e-mail, phone or address in what is sent',
      not exists (select 1 from after where record::text ~* 'ernelaine|example\.test|0917|rizal')),
 (7, 'every other key unchanged', not exists (select 1 from before b join after a using (record_key)
      where b.record <> (a.record - 'customer_name_masked'))),
 (8, 'browser roles cannot run mask_name', not has_function_privilege('anon', 'omnispace_api.mask_name(text)', 'execute')
      and not has_function_privilege('authenticated', 'omnispace_api.mask_name(text)', 'execute'));
\i ../050_progear_masked_customer_names_rollback.sql
insert into checks values
 (9, 'rollback restores the view exactly', not exists (select * from before except select record_key, record from omnispace_api.v_order_lines)
      and (select count(*) from omnispace_api.v_order_lines) = 3),
 (10, 'rollback drops mask_name', to_regprocedure('omnispace_api.mask_name(text)') is null);
select n, name, ok from checks order by n;
select case when bool_and(ok) and count(*) = 10 then 'PSG_050_PASSED (' || count(*) || ' checks)' else 'PSG_050_FAILED' end from checks;
