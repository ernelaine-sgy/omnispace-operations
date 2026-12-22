-- Local test of patch 050 (ZPU) on stand-in objects (PostgreSQL 16+). Never a real project.
--   createdb zpu050 && psql -v ON_ERROR_STOP=1 -d zpu050 -f test_050.sql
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

\o /dev/null
\i ../050_zpu_customer_ref_and_masked_names_rollback.sql
\o
create temp table before as select record_key, record from omnispace_api.v_order_lines;
\i ../050_zpu_customer_ref_and_masked_names.sql
create temp table after as select record_key, record from omnispace_api.v_order_lines;
create temp table checks (n int, name text, ok boolean);
insert into checks values
 (1, 'same rows before and after', (select count(*) from before) = 3 and (select count(*) from after) = 3),
 (2, 'customer code is the ordering account', (select record ->> 'customer_ref' from after where record_key = '101') = 'ZPU-CUST-11111111-1111-1111-1111-111111111111'),
 (3, 'masked name sent', (select record ->> 'customer_name_masked' from after where record_key = '101') = 'E******** S*'),
 (4, 'no account: no code, no name', (select record ->> 'customer_ref' is null and record ->> 'customer_name_masked' is null from after where record_key = '102')),
 (5, 'no real name, e-mail, phone or address in what is sent', not exists (select 1 from after where record::text ~* 'ernelaine|example\.test|0917|rizal')),
 (6, 'every other key unchanged', not exists (select 1 from before b join after a using (record_key)
      where (b.record - 'customer_ref') <> (a.record - 'customer_ref' - 'customer_name_masked'))),
 (7, 'deleted lines unchanged', (select record from before where record_key = '999') = (select record from after where record_key = '999')),
 (8, 'browser roles cannot run mask_name', not has_function_privilege('anon', 'omnispace_api.mask_name(text)', 'execute')
      and not has_function_privilege('authenticated', 'omnispace_api.mask_name(text)', 'execute'));
\i ../050_zpu_customer_ref_and_masked_names_rollback.sql
insert into checks values
 (9, 'rollback restores the view exactly', not exists (select * from before except select record_key, record from omnispace_api.v_order_lines)
      and (select count(*) from omnispace_api.v_order_lines) = 3),
 (10, 'rollback drops mask_name', to_regprocedure('omnispace_api.mask_name(text)') is null);
select n, name, ok from checks where not ok;
select case when bool_and(ok) and count(*) = 10 then 'ZPU_050_PASSED (' || count(*) || ' checks)' else 'ZPU_050_FAILED' end from checks;
