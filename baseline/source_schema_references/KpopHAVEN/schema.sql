-- K-Pop Haven PH: schema.sql
-- Run order: 1) schema.sql  2) seed.sql  3) migration.sql
-- For a new, empty Supabase project. Recorded there as create_store_dashboard_schema.
-- BEGIN
create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null,
  role text not null check (role in ('admin','staff'))
);

create table public.products (
  id bigint generated always as identity primary key,
  name text not null,
  category text not null,
  group_name text not null,
  supplier text not null,
  price numeric(10,2) not null check (price >= 0)
);

create table public.inventory (
  product_id bigint not null references public.products(id) on delete cascade,
  branch text not null check (branch in ('Silay','Talisay','Bacolod')),
  stock integer not null default 0 check (stock >= 0),
  primary key (product_id, branch)
);

create table public.customers (
  id bigint generated always as identity primary key,
  name text not null,
  email text not null unique
);

create table public.orders (
  id bigint generated always as identity primary key,
  order_no text not null unique,
  customer_id bigint references public.customers(id) on delete set null,
  customer_name text not null,
  status text not null check (status in ('Pending','Processing','Paid','Shipped','Ready for Pickup')),
  order_date date not null default current_date
);

create table public.order_items (
  id bigint generated always as identity primary key,
  order_id bigint not null references public.orders(id) on delete cascade,
  product_id bigint references public.products(id) on delete set null,
  item_name text not null,
  quantity integer not null default 1 check (quantity > 0),
  unit_price numeric(10,2) not null check (unit_price >= 0)
);

create table public.vouchers (
  id bigint generated always as identity primary key,
  code text not null unique,
  discount text not null,
  minimum_spend numeric(10,2) not null default 0,
  uses integer not null default 0,
  max_uses integer not null,
  status text not null check (status in ('Active','Expired','Scheduled'))
);

create index on public.orders (customer_id);
create index on public.order_items (order_id);
create index on public.order_items (product_id);

create schema if not exists private;
grant usage on schema private to authenticated;

create function private.user_role() returns text
language sql stable security definer set search_path = ''
as $$ select role from public.profiles where id = (select auth.uid()) $$;
revoke all on function private.user_role() from public;
grant execute on function private.user_role() to authenticated;

alter table public.profiles enable row level security;
alter table public.products enable row level security;
alter table public.inventory enable row level security;
alter table public.customers enable row level security;
alter table public.orders enable row level security;
alter table public.order_items enable row level security;
alter table public.vouchers enable row level security;

revoke all on public.profiles, public.products, public.inventory, public.customers, public.orders, public.order_items, public.vouchers from anon, authenticated;
grant select on public.profiles, public.products, public.inventory, public.customers, public.orders, public.order_items, public.vouchers to authenticated;
grant insert, delete on public.products, public.customers to authenticated;
grant insert on public.inventory to authenticated;
grant update (stock) on public.inventory to authenticated;

create policy "read own profile" on public.profiles for select to authenticated using (id = (select auth.uid()));

create policy "team reads products" on public.products for select to authenticated using ((select private.user_role()) in ('admin','staff'));
create policy "admin adds products" on public.products for insert to authenticated with check ((select private.user_role()) = 'admin');
create policy "admin removes products" on public.products for delete to authenticated using ((select private.user_role()) = 'admin');

create policy "team reads inventory" on public.inventory for select to authenticated using ((select private.user_role()) in ('admin','staff'));
create policy "admin adds inventory" on public.inventory for insert to authenticated with check ((select private.user_role()) = 'admin');
create policy "team adjusts stock" on public.inventory for update to authenticated using ((select private.user_role()) in ('admin','staff')) with check ((select private.user_role()) in ('admin','staff'));

create policy "team reads customers" on public.customers for select to authenticated using ((select private.user_role()) in ('admin','staff'));
create policy "admin adds customers" on public.customers for insert to authenticated with check ((select private.user_role()) = 'admin');
create policy "admin removes customers" on public.customers for delete to authenticated using ((select private.user_role()) = 'admin');

create policy "team reads orders" on public.orders for select to authenticated using ((select private.user_role()) in ('admin','staff'));
create policy "team reads order items" on public.order_items for select to authenticated using ((select private.user_role()) in ('admin','staff'));
create policy "admin reads vouchers" on public.vouchers for select to authenticated using ((select private.user_role()) = 'admin');

create function public.add_product(p_name text, p_category text, p_group text, p_supplier text, p_price numeric, p_silay int, p_talisay int, p_bacolod int)
returns bigint language plpgsql security invoker set search_path = ''
as $$
declare new_id bigint;
begin
  insert into public.products (name, category, group_name, supplier, price)
  values (p_name, p_category, p_group, p_supplier, p_price) returning id into new_id;
  insert into public.inventory (product_id, branch, stock)
  values (new_id, 'Silay', p_silay), (new_id, 'Talisay', p_talisay), (new_id, 'Bacolod', p_bacolod);
  return new_id;
end $$;

create function public.adjust_stock(p_product_id bigint, p_branch text, p_amount int)
returns integer language sql security invoker set search_path = ''
as $$
  update public.inventory set stock = greatest(0, stock + p_amount)
  where product_id = p_product_id and branch = p_branch
  returning stock
$$;

revoke all on function public.add_product(text,text,text,text,numeric,int,int,int) from public, anon;
revoke all on function public.adjust_stock(bigint,text,int) from public, anon;
grant execute on function public.add_product(text,text,text,text,numeric,int,int,int) to authenticated;
grant execute on function public.adjust_stock(bigint,text,int) to authenticated;
