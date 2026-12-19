-- Stand-in for the parts of ZPU's database that 040 touches. Not ZPU's real schema: just the six tables
-- (one id column each, products also has stock), schema omnispace_api from 020, and a pg_net stand-in that
-- records each request in net.calls inside the caller's transaction, as pg_net's own queue table does.
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then create role authenticated nologin; end if;
end $$;
create schema if not exists extensions;
create extension if not exists pgcrypto schema extensions;
create table public.products (id int primary key, name text, stock int not null default 0);
create table public.product_costs (id int primary key, product_id int, unit_cost numeric);
create table public.orders (id int primary key, status text);
create table public.order_items (id int primary key, order_id int, qty int);
create table public.order_returns (id int primary key, order_item_id int);
create table public.expenses (id int primary key, amount numeric);
insert into public.products select g, 'Product ' || g, 10 from generate_series(1, 5) g;
grant select, insert, update, delete on public.products to authenticated;
create schema omnispace_api;
