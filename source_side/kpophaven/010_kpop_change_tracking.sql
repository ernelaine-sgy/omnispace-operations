-- =====================================================================
-- K-POP HAVEN PH: change tracking for OmniSpace, version 2
-- Written for KPOP_HAVEN_PH_FINAL_SCHEMA.sql (capture 2026-12-13 10:59:29 Asia/Manila,
-- 35 migrations, SQL SHA-256 8121fc86...d452). It REPLACES the earlier
-- baseline/approved_baseline/task2_kpop_v1.3/sql/010_kpop_change_tracking.sql, which was written for the old
-- schema (orders.order_date, orders.order_no, order_items.id) and fails on the final schema at its first statement.
--
-- STATUS: proposed, for K-POP HAVEN PH's review. Tested only on a LOCAL PostgreSQL 16 copy of the final schema.
-- Run it in a real project only after K-POP HAVEN PH and the OmniSpace owner both approve.
--
-- WHAT IT DOES (additive only):
--   1. Adds one column, omnispace_updated_at timestamptz NOT NULL DEFAULT now(), to the nine tables the OmniSpace
--      adapter will read: orders, order_items, products, product_variants, categories, artists, inventory,
--      claims, refunds.
--   2. Adds a BEFORE INSERT OR UPDATE trigger on each, which sets the column to now(). This lets OmniSpace pull only
--      what changed since its last sync.
--   3. Adds omnispace_api.deleted_row and AFTER DELETE triggers on orders, order_items, products, product_variants,
--      claims and refunds. Today the application never deletes these rows (no DELETE statement in any routine, no
--      ON DELETE CASCADE into them). The log only makes a manual deletion visible to OmniSpace instead of silent.
--   4. Two indexes so the adapter can page by (omnispace_updated_at, key).
--
-- WHAT IT DOES NOT DO:
--   * It does not change any existing column, value, constraint, policy, grant, function or the existing
--     catalog_attachment_guard trigger. Routines that copy orders rows use public.orders%rowtype, so they absorb the
--     new column; inserts into these tables name their columns, so the default fills it.
--   * It grants nothing to anon, authenticated or service_role, and exposes nothing through the Data API.
--   * It reads no personal data.
--
-- BACKFILL (honest times, not "now", where the schema knows them):
--   orders       latest of placed_at and the order's last order_events.occurred_at
--   order_items  the parent order's value
--   claims       latest of created_at and inspected_at
--   refunds      latest of created_at and completed_at
--   products, product_variants, categories, artists, inventory: the schema records no time, so the time this
--   script runs. The first OmniSpace sync reads every row anyway.
--
-- Safe to run more than once. Runs as one transaction. The rollback is in 010_kpop_change_tracking_rollback.sql.
-- =====================================================================
begin;

create schema if not exists omnispace_api;
revoke all on schema omnispace_api from public, anon, authenticated;

create or replace function omnispace_api.touch_updated_at() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.omnispace_updated_at := now();
  return new;
end $$;

create table if not exists omnispace_api.deleted_row (
  table_name text        not null,
  row_key    text        not null,
  deleted_at timestamptz not null default now(),
  primary key (table_name, row_key, deleted_at)
);
alter table omnispace_api.deleted_row enable row level security;   -- no policies: nobody reads it through the API
revoke all on omnispace_api.deleted_row from public, anon, authenticated;

create or replace function omnispace_api.log_deleted_row() returns trigger
language plpgsql set search_path = '' as $$
begin
  -- separate statements: order_items has no id column, and PL/pgSQL resolves record fields per statement
  if tg_table_name = 'order_items' then
    insert into omnispace_api.deleted_row (table_name, row_key) values (tg_table_name, old.order_id::text || ':' || old.variant_id::text);
  else
    insert into omnispace_api.deleted_row (table_name, row_key) values (tg_table_name, old.id::text);
  end if;
  return old;
end $$;
revoke all on function omnispace_api.touch_updated_at(), omnispace_api.log_deleted_row() from public, anon, authenticated;

-- 1. columns (nullable first, so the backfill can fill them before NOT NULL is set)
alter table public.orders           add column if not exists omnispace_updated_at timestamptz;
alter table public.order_items      add column if not exists omnispace_updated_at timestamptz;
alter table public.products         add column if not exists omnispace_updated_at timestamptz;
alter table public.product_variants add column if not exists omnispace_updated_at timestamptz;
alter table public.categories       add column if not exists omnispace_updated_at timestamptz;
alter table public.artists          add column if not exists omnispace_updated_at timestamptz;
alter table public.inventory        add column if not exists omnispace_updated_at timestamptz;
alter table public.claims           add column if not exists omnispace_updated_at timestamptz;
alter table public.refunds          add column if not exists omnispace_updated_at timestamptz;

-- 2. backfill (only rows not yet stamped, so a second run changes nothing)
update public.orders o
   set omnispace_updated_at = greatest(o.placed_at,
                                       (select max(e.occurred_at) from public.order_events e where e.order_id = o.id))
 where o.omnispace_updated_at is null;
update public.order_items i set omnispace_updated_at = o.omnispace_updated_at
  from public.orders o where o.id = i.order_id and i.omnispace_updated_at is null;
update public.claims  set omnispace_updated_at = greatest(created_at, inspected_at) where omnispace_updated_at is null;
update public.refunds set omnispace_updated_at = greatest(created_at, completed_at) where omnispace_updated_at is null;
update public.products         set omnispace_updated_at = now() where omnispace_updated_at is null;
update public.product_variants set omnispace_updated_at = now() where omnispace_updated_at is null;
update public.categories       set omnispace_updated_at = now() where omnispace_updated_at is null;
update public.artists          set omnispace_updated_at = now() where omnispace_updated_at is null;
update public.inventory        set omnispace_updated_at = now() where omnispace_updated_at is null;

-- 3. NOT NULL + default, then the triggers
do $$
declare t text;
begin
  foreach t in array array['orders','order_items','products','product_variants','categories','artists','inventory','claims','refunds'] loop
    execute format('alter table public.%I alter column omnispace_updated_at set default now(), alter column omnispace_updated_at set not null', t);
    execute format('drop trigger if exists omnispace_touch_updated_at on public.%I', t);
    execute format('create trigger omnispace_touch_updated_at before insert or update on public.%I
                    for each row execute function omnispace_api.touch_updated_at()', t);
  end loop;
  foreach t in array array['orders','order_items','products','product_variants','claims','refunds'] loop
    execute format('drop trigger if exists omnispace_log_deleted_row on public.%I', t);
    execute format('create trigger omnispace_log_deleted_row after delete on public.%I
                    for each row execute function omnispace_api.log_deleted_row()', t);
  end loop;
end $$;

-- 4. paging indexes for the two largest tables
create index if not exists orders_omnispace_updated_at_idx      on public.orders (omnispace_updated_at, id);
create index if not exists order_items_omnispace_updated_at_idx on public.order_items (omnispace_updated_at, order_id, variant_id);

commit;
