-- Rollback of migration 32: restores integration._city_key and integration._payment_method_key exactly as migration
-- 24 created them. The key counters stay where migration 32 set them (a counter is never moved backwards).
begin;

do $$ begin
  if position('if r is null then' in pg_get_functiondef('integration._city_key(text,text,text)'::regprocedure)) = 0 then
    raise exception 'M32 is not installed here; nothing to roll back.';
  end if;
end $$;

create or replace function integration._city_key(p_region text, p_province text, p_city text) returns int
language plpgsql set search_path = '' as $$
declare r smallint; p int; c int;
begin
  insert into core.dim_region (region_name) values (coalesce(left(p_region, 120), 'Unknown'))
  on conflict (region_name) do nothing;
  select region_key into r from core.dim_region where region_name = coalesce(left(p_region, 120), 'Unknown');
  insert into core.dim_province (region_key, province_name) values (r, coalesce(left(p_province, 120), 'Unknown'))
  on conflict (region_key, province_name) do nothing;
  select province_key into p from core.dim_province where region_key = r and province_name = coalesce(left(p_province, 120), 'Unknown');
  insert into core.dim_city (province_key, city_name) values (p, coalesce(left(p_city, 120), 'Unknown'))
  on conflict (province_key, city_name) do nothing;
  select city_key into c from core.dim_city where province_key = p and city_name = coalesce(left(p_city, 120), 'Unknown');
  return c;
end $$;

create or replace function integration._payment_method_key(p_method text) returns smallint language plpgsql set search_path = '' as $$
declare k smallint;
begin
  insert into core.dim_payment_method (payment_type_key, method_name)
  select payment_type_key, coalesce(left(p_method, 80), 'Unknown') from core.dim_payment_type where type_name = 'Unknown'
  on conflict (method_name) do nothing;
  select payment_method_key into k from core.dim_payment_method where method_name = coalesce(left(p_method, 80), 'Unknown');
  return k;
end $$;

select audit.write_event('migration.rollback_m32_loader_key_counters', 'integration', null, null, 'success',
  '{"rolled_back":["20261212000032"],"data":"key counters left as set"}'::jsonb, 'system');
commit;
