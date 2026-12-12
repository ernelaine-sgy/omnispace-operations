-- K-Pop Haven PH: migration.sql
-- Adds order creation with stock deduction. Run after schema.sql and seed.sql.
-- Already applied to "kpophavenph db" (recorded as add_create_order): do not rerun it there.
-- BEGIN
alter table public.orders add column branch text check (branch in ('Silay','Talisay','Bacolod'));

create sequence private.order_no_seq start with 1049;

create function private.create_order(p_customer_id bigint, p_branch text, p_status text, p_items jsonb)
returns text language plpgsql security definer set search_path = ''
as $$
declare
  v_name text := 'Walk-in customer';
  v_order_id bigint;
  v_order_no text;
  v_item record;
  v_product public.products%rowtype;
begin
  if coalesce(private.user_role() in ('admin','staff'), false) is not true then
    raise exception 'You do not have permission to create orders.';
  end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then
    raise exception 'Add at least one item.';
  end if;
  if exists (select 1 from jsonb_to_recordset(p_items) as i(product_id bigint, quantity int)
             where i.product_id is null or i.quantity is null or i.quantity <= 0) then
    raise exception 'Each item needs a product and a quantity of 1 or more.';
  end if;
  if p_customer_id is not null then
    select name into v_name from public.customers where id = p_customer_id;
    if not found then raise exception 'Customer not found.'; end if;
  end if;

  v_order_no := '#KPH-' || nextval('private.order_no_seq');
  insert into public.orders (order_no, customer_id, customer_name, status, branch, order_date)
  values (v_order_no, p_customer_id, v_name, p_status, p_branch, (now() at time zone 'Asia/Manila')::date)
  returning id into v_order_id;

  for v_item in
    select i.product_id, sum(i.quantity)::int as quantity
    from jsonb_to_recordset(p_items) as i(product_id bigint, quantity int)
    group by i.product_id order by i.product_id
  loop
    select * into v_product from public.products where id = v_item.product_id;
    if not found then raise exception 'Product not found.'; end if;
    update public.inventory set stock = stock - v_item.quantity
    where product_id = v_item.product_id and branch = p_branch and stock >= v_item.quantity;
    if not found then
      raise exception 'Not enough stock of % at % branch.', v_product.name, p_branch;
    end if;
    insert into public.order_items (order_id, product_id, item_name, quantity, unit_price)
    values (v_order_id, v_product.id, v_product.name, v_item.quantity, v_product.price);
  end loop;

  return v_order_no;
end $$;

create function public.create_order(p_customer_id bigint, p_branch text, p_status text, p_items jsonb)
returns text language sql security invoker set search_path = ''
as $$ select private.create_order(p_customer_id, p_branch, p_status, p_items) $$;

revoke all on function private.create_order(bigint,text,text,jsonb) from public, anon;
revoke all on function public.create_order(bigint,text,text,jsonb) from public, anon;
grant execute on function private.create_order(bigint,text,text,jsonb) to authenticated;
grant execute on function public.create_order(bigint,text,text,jsonb) to authenticated;
