-- =====================================================================
-- KpopHAVEN PH: change tracking for OmniSpace (PROPOSED, decision D2).
-- Additive and reversible. Not applied to any real project. Stage first.
-- Adds updated_at to orders, order_items and products, kept current by a trigger.
-- Backfill is honest, not "now": an order's time is only known to the day, so its
-- backfilled updated_at is the start of its Manila order date. Products have no date
-- at all, so they are stamped with the migration time.
-- Rollback: drop the three triggers, the three columns and omnispace_api.set_updated_at().
-- =====================================================================
begin;
create schema if not exists omnispace_api;

create or replace function omnispace_api.set_updated_at() returns trigger
language plpgsql as $$ begin new.updated_at := now(); return new; end $$;

alter table public.orders      add column if not exists updated_at timestamptz;
alter table public.order_items add column if not exists updated_at timestamptz;
alter table public.products    add column if not exists updated_at timestamptz;

update public.orders set updated_at = (order_date::timestamp at time zone 'Asia/Manila') where updated_at is null;
update public.order_items i set updated_at = o.updated_at from public.orders o where o.id = i.order_id and i.updated_at is null;
update public.products set updated_at = now() where updated_at is null;

alter table public.orders      alter column updated_at set not null, alter column updated_at set default now();
alter table public.order_items alter column updated_at set not null, alter column updated_at set default now();
alter table public.products    alter column updated_at set not null, alter column updated_at set default now();

drop trigger if exists trg_omnispace_updated_at on public.orders;
create trigger trg_omnispace_updated_at before insert or update on public.orders
  for each row execute function omnispace_api.set_updated_at();
drop trigger if exists trg_omnispace_updated_at on public.order_items;
create trigger trg_omnispace_updated_at before insert or update on public.order_items
  for each row execute function omnispace_api.set_updated_at();
drop trigger if exists trg_omnispace_updated_at on public.products;
create trigger trg_omnispace_updated_at before insert or update on public.products
  for each row execute function omnispace_api.set_updated_at();

create index if not exists orders_updated_at_idx on public.orders (updated_at, order_no);
create index if not exists order_items_updated_at_idx on public.order_items (updated_at, id);
commit;
