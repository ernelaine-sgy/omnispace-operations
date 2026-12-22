-- Local test of patch 050 (KpopHAVEN) on stand-in objects (PostgreSQL 16+). Never a real project.
--   createdb kpop050 && psql -v ON_ERROR_STOP=1 -d kpop050 -f test_050.sql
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
\o /dev/null
\i ../050_kpop_customer_ref_and_masked_names_rollback.sql
\o
create temp table before as select record_key, record from omnispace_api.v_order_lines;

\i ../050_kpop_customer_ref_and_masked_names.sql
create temp table after as select record_key, record from omnispace_api.v_order_lines;
create temp table checks (n int, name text, ok boolean);
insert into checks values
 (1, 'mask_name: two words', omnispace_api.mask_name('Ernelaine Sy') = 'E******** S*'),
 (2, 'mask_name: lower case and extra spaces', omnispace_api.mask_name('  jose   dela cruz  ') = 'J*** D*** C***'),
 (3, 'mask_name: digits only gives null', omnispace_api.mask_name('123 456') is null),
 (4, 'mask_name: null and blank give null', omnispace_api.mask_name(null) is null and omnispace_api.mask_name('   ') is null),
 (5, 'mask_name: one-letter word still gets a star', omnispace_api.mask_name('J Lo') = 'J* L*'),
 (6, 'mask_name: at most nine stars and five words', omnispace_api.mask_name('Maximiliano a b c d e f') = 'M********* A* B* C* D*'),
 (7, 'same rows before and after', (select count(*) from before) = (select count(*) from after)
      and not exists (select record_key from before except select record_key from after)),
 (8, 'customer code sent for orders with a customer',
      (select record ->> 'customer_ref' from after where record_key = 'L1') = 'KPH-CUST-11111111-1111-1111-1111-111111111111'),
 (9, 'masked name sent', (select record ->> 'customer_name_masked' from after where record_key = 'L1') = 'E******** S*'),
 (10, 'no customer: no code, no name', (select record ->> 'customer_ref' is null and record ->> 'customer_name_masked' is null
      from after where record_key = 'L3')),
 (11, 'unusable name: code but no name', (select record ->> 'customer_ref' is not null and record ->> 'customer_name_masked' is null
      from after where record_key = 'L4')),
 (12, 'no real name, e-mail or phone anywhere in what is sent',
      not exists (select 1 from after where record::text ~* 'ernelaine|jose|example\.test|0917')),
 (13, 'every other key unchanged', not exists (select 1 from before b join after a using (record_key)
      where (b.record - 'customer_ref') <> (a.record - 'customer_ref' - 'customer_name_masked'))),
 (14, 'deleted lines unchanged', (select record from before where record ->> 'is_deleted' = 'true')
      = (select record from after where record ->> 'is_deleted' = 'true')),
 (15, 'browser roles cannot run mask_name', not has_function_privilege('anon', 'omnispace_api.mask_name(text)', 'execute')
      and not has_function_privilege('authenticated', 'omnispace_api.mask_name(text)', 'execute'));
\i ../050_kpop_customer_ref_and_masked_names_rollback.sql
insert into checks values
 (16, 'rollback restores the view exactly', not exists (select * from before except select record_key, record from omnispace_api.v_order_lines)
      and (select count(*) from before) = (select count(*) from omnispace_api.v_order_lines)),
 (17, 'rollback drops mask_name', to_regprocedure('omnispace_api.mask_name(text)') is null);
select n, name, ok from checks order by n;
select case when bool_and(ok) and count(*) = 17 then 'KPOP_050_PASSED (' || count(*) || ' checks)' else 'KPOP_050_FAILED' end from checks;
