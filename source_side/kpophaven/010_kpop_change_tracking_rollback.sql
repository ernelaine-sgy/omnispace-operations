-- =====================================================================
-- K-POP HAVEN PH: remove OmniSpace change tracking (undoes 010_kpop_change_tracking.sql, version 2)
-- Removes exactly what version 2 added. Touches no application column, value, policy or grant.
-- If the OmniSpace adapter (020) or gateway (030) is installed, remove those first: they depend on these columns.
-- Safe to run more than once. One transaction.
-- =====================================================================
begin;
do $$
declare t text;
begin
  foreach t in array array['orders','order_items','products','product_variants','categories','artists','inventory','claims','refunds'] loop
    execute format('drop trigger if exists omnispace_touch_updated_at on public.%I', t);
    execute format('drop trigger if exists omnispace_log_deleted_row on public.%I', t);
    execute format('alter table public.%I drop column if exists omnispace_updated_at', t);   -- drops its index too
  end loop;
end $$;
drop function if exists omnispace_api.touch_updated_at();
drop function if exists omnispace_api.log_deleted_row();
drop table if exists omnispace_api.deleted_row;
-- the schema is removed only when nothing else of OmniSpace lives in it
do $$ begin
  if not exists (select from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'omnispace_api')
     and not exists (select from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'omnispace_api') then
    drop schema if exists omnispace_api;
  end if;
end $$;
commit;
