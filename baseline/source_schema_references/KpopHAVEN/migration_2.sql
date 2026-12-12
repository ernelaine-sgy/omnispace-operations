-- K-Pop Haven PH: migration_2.sql
-- Adds order status changes and cancellation. Run after migration.sql.
-- Already applied to "kpophavenph db" (recorded as add_order_status_and_cancel): do not rerun it there.
-- BEGIN
alter table public.orders drop constraint orders_status_check;
alter table public.orders add constraint orders_status_check
  check (status in ('Pending','Processing','Paid','Shipped','Ready for Pickup','Cancelled'));

-- New orders cannot start as Cancelled.
create or replace function public.create_order(p_customer_id bigint, p_branch text, p_status text, p_items jsonb)
returns text language plpgsql security invoker set search_path = ''
as $$
begin
  if p_status = 'Cancelled' then
    raise exception 'A new order cannot be Cancelled.';
  end if;
  return private.create_order(p_customer_id, p_branch, p_status, p_items);
end $$;

create function private.set_order_status(p_order_no text, p_status text)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  v_role text := private.user_role();
  v_order public.orders%rowtype;
begin
  if coalesce(v_role in ('admin','staff'), false) is not true then
    raise exception 'You do not have permission to update orders.';
  end if;
  if p_status = 'Cancelled' and v_role <> 'admin' then
    raise exception 'Only an administrator can cancel an order.';
  end if;
  select * into v_order from public.orders where order_no = p_order_no for update;
  if not found then raise exception 'Order not found.'; end if;
  if v_order.status = 'Cancelled' then
    raise exception 'This order is already cancelled.';
  end if;

  update public.orders set status = p_status where id = v_order.id;

  -- Return stock once. Orders without a branch never deducted any.
  if p_status = 'Cancelled' and v_order.branch is not null then
    update public.inventory i set stock = i.stock + r.quantity
    from (select product_id, sum(quantity)::int as quantity from public.order_items
          where order_id = v_order.id and product_id is not null group by product_id) r
    where i.product_id = r.product_id and i.branch = v_order.branch;
  end if;
end $$;

create function public.set_order_status(p_order_no text, p_status text)
returns void language sql security invoker set search_path = ''
as $$ select private.set_order_status(p_order_no, p_status) $$;

revoke all on function private.set_order_status(text,text) from public, anon;
revoke all on function public.set_order_status(text,text) from public, anon;
grant execute on function private.set_order_status(text,text) to authenticated;
grant execute on function public.set_order_status(text,text) to authenticated;
