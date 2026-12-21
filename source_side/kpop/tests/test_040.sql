-- Local test of patch 040 on a minimal copy of the KpopHAVEN store's tables (PostgreSQL 16+).
--   createdb kpop040 && psql -v ON_ERROR_STOP=1 -d kpop040 -f test_040.sql
-- Builds the objects the patch touches as they are in the store (21 Dec 2026), applies 040, checks the rows and the
-- paging of omnispace_sync.get_v14_page, then applies the rollback and checks the entity is empty again.
\set ON_ERROR_STOP 1
create schema if not exists auth;
create or replace function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('test.uid', true), '')::uuid $$;
create schema omnispace_api;
create schema omnispace_sync;
create table omnispace_sync.allowed_user (user_id uuid primary key);
create function omnispace_api.manila_date(ts timestamptz) returns date language sql immutable set search_path to ''
  as $$ select (ts at time zone 'Asia/Manila')::date $$;
create table public.suppliers (id uuid primary key, name text, contact jsonb);
create table public.products (id uuid primary key, name text, supplier_id uuid references public.suppliers);
create table public.product_variants (id uuid primary key, product_id uuid references public.products);
create table public.inventory_movements (id uuid primary key, branch_id uuid, variant_id uuid, order_id uuid, actor_id uuid,
  reason text, on_hand_delta int, reserved_delta int, created_at timestamptz, operation_key uuid, return_claim_id uuid, report_origin text);
-- The store's views before the patch (the other v1.4 views only need their columns here).
create view omnispace_api.v14_product_variants as select null::text as source_variant_id, null::timestamptz as source_updated_at where false;
create view omnispace_api.v14_inventory_movements as select null::text as source_movement_id, null::timestamptz as source_updated_at where false;
create view omnispace_api.v14_promotions as select null::text as promotion_id, null::timestamptz as source_updated_at where false;
\i ../040_kpop_v14_purchase_receipts_rollback.sql

insert into public.suppliers values ('00000000-0000-0000-0000-0000000000a1', 'HYBE', null);
insert into public.products values ('00000000-0000-0000-0000-0000000000b1', 'Album', '00000000-0000-0000-0000-0000000000a1'),
                                   ('00000000-0000-0000-0000-0000000000b2', 'Poster', null);
insert into public.product_variants values ('00000000-0000-0000-0000-0000000000c1', '00000000-0000-0000-0000-0000000000b1'),
                                           ('00000000-0000-0000-0000-0000000000c2', '00000000-0000-0000-0000-0000000000b2');
insert into public.inventory_movements (id, variant_id, order_id, reason, on_hand_delta, reserved_delta, created_at, return_claim_id)
select ('00000000-0000-0000-0001-' || lpad(g::text, 12, '0'))::uuid,
       case when g % 2 = 0 then '00000000-0000-0000-0000-0000000000c1'::uuid else '00000000-0000-0000-0000-0000000000c2'::uuid end,
       null, 'Opening stock', 10, 0, timestamptz '2023-12-30 16:30:00+00' + (g / 3) * interval '1 day', null
  from generate_series(1, 7) g;
-- Not stock received: a sale, a reservation, a return restock and a stock correction downward.
insert into public.inventory_movements (id, variant_id, order_id, reason, on_hand_delta, reserved_delta, created_at, return_claim_id) values
  ('00000000-0000-0000-0002-000000000001', '00000000-0000-0000-0000-0000000000c1', '00000000-0000-0000-0000-00000000d001', 'Sale', -1, 0, now(), null),
  ('00000000-0000-0000-0002-000000000002', '00000000-0000-0000-0000-0000000000c1', '00000000-0000-0000-0000-00000000d001', 'Stock reservation', 0, 1, now(), null),
  ('00000000-0000-0000-0002-000000000003', '00000000-0000-0000-0000-0000000000c1', null, 'Return', 1, 0, now(), '00000000-0000-0000-0000-00000000e001'),
  ('00000000-0000-0000-0002-000000000004', '00000000-0000-0000-0000-0000000000c1', null, 'Correction', -2, 0, now(), null);

insert into omnispace_sync.allowed_user values ('00000000-0000-0000-0000-00000000f001');
select set_config('test.uid', '00000000-0000-0000-0000-00000000f001', false);

do $$ begin
  if (omnispace_sync.get_v14_page('v14_purchase_receipts') ->> 'count')::int <> 0 then raise exception 'FAIL before patch: entity not empty'; end if;
  raise notice 'PASS  before the patch the entity is empty';
end $$;

\i ../040_kpop_v14_purchase_receipts.sql

do $$
declare r jsonb; p1 jsonb; p2 jsonb; n int; first_day date;
begin
  if (select count(*) from omnispace_api.v14_purchase_receipts) <> 7 then raise exception 'FAIL: 7 stock-in lines expected'; end if;
  raise notice 'PASS  only stock-in movements (no order, no return claim, units added) are sent: 7';
  if (select sum(received_qty) from omnispace_api.v14_purchase_receipts) <> 70 then raise exception 'FAIL: 70 units'; end if;
  raise notice 'PASS  units received add up (70)';
  if (select count(*) from omnispace_api.v14_purchase_receipts where supplier_name = 'HYBE') <> 3
     or (select count(*) from omnispace_api.v14_purchase_receipts where supplier_name = 'Supplier not recorded') <> 4 then
    raise exception 'FAIL: supplier names';
  end if;
  raise notice 'PASS  each line carries its product''s supplier, or "Supplier not recorded"';
  select min(actual_receipt_date) into first_day from omnispace_api.v14_purchase_receipts;
  if first_day <> date '2023-12-31' then raise exception 'FAIL: Manila date %', first_day; end if;
  raise notice 'PASS  the receipt date is the Manila day (16:30 UTC on 30 Dec is 31 Dec)';
  if exists (select 1 from omnispace_api.v14_purchase_receipts where promised_receipt_date is not null) then raise exception 'FAIL: promised date'; end if;
  raise notice 'PASS  no promised date is claimed';

  p1 := omnispace_sync.get_v14_page('v14_purchase_receipts', '1970-01-01', null, null, 4);
  p2 := omnispace_sync.get_v14_page('v14_purchase_receipts', (p1 #>> '{next_cursor,updated_since}')::timestamptz, p1 #>> '{next_cursor,after_key}', null, 4);
  n := (p1 ->> 'count')::int + (p2 ->> 'count')::int;
  if (p1 ->> 'count')::int <> 4 or n <> 7 then raise exception 'FAIL: paging % + %', p1 ->> 'count', p2 ->> 'count'; end if;
  if exists (select 1 from jsonb_array_elements(p1 -> 'data') a join jsonb_array_elements(p2 -> 'data') b
             on a ->> 'source_receipt_item_id' = b ->> 'source_receipt_item_id') then raise exception 'FAIL: page overlap'; end if;
  raise notice 'PASS  the sync reads every line once, page by page (4 + 3)';
  if (omnispace_sync.get_v14_page('v14_product_variants') ->> 'count')::int <> 0 then raise exception 'FAIL: other entity'; end if;
  raise notice 'PASS  the other v1.4 entities are unchanged';

  perform set_config('test.uid', '00000000-0000-0000-0000-00000000f999', false);
  begin
    r := omnispace_sync.get_v14_page('v14_purchase_receipts');
    raise exception 'FAIL: stranger read';
  exception when insufficient_privilege then
    raise notice 'PASS  only the allowed sync account can read';
  end;
  perform set_config('test.uid', '00000000-0000-0000-0000-00000000f001', false);
end $$;

\i ../040_kpop_v14_purchase_receipts_rollback.sql
do $$ begin
  if (omnispace_sync.get_v14_page('v14_purchase_receipts') ->> 'count')::int <> 0 then raise exception 'FAIL rollback'; end if;
  raise notice 'PASS  the rollback empties the entity again';
end $$;
\echo 'PATCH 040: ALL CHECKS PASSED'
