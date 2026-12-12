-- =====================================================================
-- ProGear: change tracking for OmniSpace (PROPOSED source change, decision D2)
-- Additive and reversible. Adds updated_at to the tables the adapter reads,
-- backfills it from existing dates, and keeps it current with a trigger.
-- Run after the nine ProGear migrations and before 020.
-- =====================================================================
begin;

create schema if not exists omnispace_api;

create or replace function omnispace_api.set_updated_at()
returns trigger language plpgsql as $$
begin
  new.updated_at := now();
  return new;
end $$;

do $$
declare
  tb record;
begin
  -- table, backfill expression (parents come before children)
  for tb in select * from (values
    ('products',         'coalesce(updated_at, created_at, now())'),
    ('product_variants', 'coalesce(created_at, now())'),
    ('purchases',        'coalesce(created_at, purchase_date::timestamptz)'),
    ('purchase_items',   'coalesce(created_at, now())'),
    ('sales',            'greatest(coalesce(created_at, order_date), order_date)'),
    ('returns',          'greatest(coalesce(created_at, return_date), return_date)')
  ) as t(tbl, expr)
  loop
    if not exists (select 1 from information_schema.columns
                   where table_schema = 'public' and table_name = tb.tbl and column_name = 'updated_at') then
      execute format('alter table public.%I add column updated_at timestamptz', tb.tbl);
    end if;
    execute format('update public.%I set updated_at = %s where updated_at is null', tb.tbl, tb.expr);
    execute format('alter table public.%I alter column updated_at set default now()', tb.tbl);
    execute format('alter table public.%I alter column updated_at set not null', tb.tbl);
    execute format('drop trigger if exists trg_omnispace_updated_at on public.%I', tb.tbl);
    execute format('create trigger trg_omnispace_updated_at before update on public.%I '
                   'for each row execute function omnispace_api.set_updated_at()', tb.tbl);
  end loop;

  -- child tables with no created_at: backfill from the parent
  alter table public.sale_items   add column if not exists updated_at timestamptz;
  alter table public.return_items add column if not exists updated_at timestamptz;
  update public.sale_items   si set updated_at = s.updated_at from public.sales   s where s.id = si.sale_id   and si.updated_at is null;
  update public.return_items ri set updated_at = r.updated_at from public.returns r where r.id = ri.return_id and ri.updated_at is null;
  alter table public.sale_items   alter column updated_at set default now(), alter column updated_at set not null;
  alter table public.return_items alter column updated_at set default now(), alter column updated_at set not null;
  drop trigger if exists trg_omnispace_updated_at on public.sale_items;
  drop trigger if exists trg_omnispace_updated_at on public.return_items;
  create trigger trg_omnispace_updated_at before update on public.sale_items
    for each row execute function omnispace_api.set_updated_at();
  create trigger trg_omnispace_updated_at before update on public.return_items
    for each row execute function omnispace_api.set_updated_at();
end $$;

commit;

-- ROLLBACK (manual): for each table above
--   drop trigger trg_omnispace_updated_at on public.<table>;
--   alter table public.<table> drop column updated_at;   -- not for products, which had it already
--   drop function omnispace_api.set_updated_at();
