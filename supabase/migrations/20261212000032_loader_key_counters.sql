-- Migration 32: stop the loader from using up the region and payment-method key counters.
--
-- _city_key and _payment_method_key (migration 24) ran INSERT ... ON CONFLICT DO NOTHING on every order line. Each
-- try takes a value from the key's sequence even when the row already exists, and both keys are smallint (32,767).
-- The first central backfill (27,140 KpopHAVEN lines) used both up, so every later line failed with SQLSTATE 2200H
-- and was quarantined as LOAD_ERROR_2200H.
--
-- The helpers now look the row up first and insert only when it is missing, so a sequence value is used only for a
-- genuinely new region, province, city or payment method. The two exhausted sequences are set back to the highest
-- key in use. Function names, signatures, owners and grants are unchanged (CREATE OR REPLACE keeps them).

create or replace function integration._city_key(p_region text, p_province text, p_city text) returns int
language plpgsql set search_path = '' as $$
declare r smallint; p int; c int;
  rn text := coalesce(left(p_region, 120), 'Unknown');
  pn text := coalesce(left(p_province, 120), 'Unknown');
  cn text := coalesce(left(p_city, 120), 'Unknown');
begin
  select region_key into r from core.dim_region where region_name = rn;
  if r is null then
    insert into core.dim_region (region_name) values (rn) on conflict (region_name) do nothing;
    select region_key into r from core.dim_region where region_name = rn;
  end if;
  select province_key into p from core.dim_province where region_key = r and province_name = pn;
  if p is null then
    insert into core.dim_province (region_key, province_name) values (r, pn) on conflict (region_key, province_name) do nothing;
    select province_key into p from core.dim_province where region_key = r and province_name = pn;
  end if;
  select city_key into c from core.dim_city where province_key = p and city_name = cn;
  if c is null then
    insert into core.dim_city (province_key, city_name) values (p, cn) on conflict (province_key, city_name) do nothing;
    select city_key into c from core.dim_city where province_key = p and city_name = cn;
  end if;
  return c;
end $$;

create or replace function integration._payment_method_key(p_method text) returns smallint
language plpgsql set search_path = '' as $$
declare k smallint; mn text := coalesce(left(p_method, 80), 'Unknown');
begin
  select payment_method_key into k from core.dim_payment_method where method_name = mn;
  if k is null then
    insert into core.dim_payment_method (payment_type_key, method_name)
    select payment_type_key, mn from core.dim_payment_type where type_name = 'Unknown'
    on conflict (method_name) do nothing;
    select payment_method_key into k from core.dim_payment_method where method_name = mn;
  end if;
  return k;
end $$;

-- Set each smallint key counter back to the highest key in use (next value = highest + 1).
select setval('core.dim_region_region_key_seq', coalesce((select max(region_key) from core.dim_region), 1),
              (select count(*) > 0 from core.dim_region));
select setval('core.dim_payment_method_payment_method_key_seq',
              coalesce((select max(payment_method_key) from core.dim_payment_method), 1),
              (select count(*) > 0 from core.dim_payment_method));
