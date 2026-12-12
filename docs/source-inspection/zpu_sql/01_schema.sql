-- =====================================================================
-- ZPU Computers PH: ONE Supabase project for the storefront and the portal
-- UPDATED 2026-12-09 to match the live database (read directly from the live project).
--
-- Use this to build a NEW project: run it once in Supabase > SQL Editor > New query.
-- Your current project already has all of this, so you do not need to run it there.
-- Payments: Cash on Delivery, Digital Wallet (GCash, PayMaya), Bank Transfer (BDO, BPI, China Bank, RCBC),
-- Credit Card and Debit Card (card bank: BDO, BPI, RCBC or China Bank). These are practice payments: any
-- wallet, bank or card number is accepted, and so is any PIN of 4 to 6 digits (the first PIN is saved hashed).
-- =====================================================================

-- ---------- Accounts ----------
-- Every person who signs up (customer, staff or admin) gets a profile row,
-- a payment account (mobile number + practice bank account) and a wallet.
create table if not exists public.profiles (
  id         uuid primary key references auth.users(id) on delete cascade,
  email      text,
  full_name  text,
  role       text not null default 'customer' check (role in ('customer','staff','admin')),
  active     boolean not null default true,
  created_at timestamptz not null default now()
);

-- the PIN for wallet and bank payments is hashed with pgcrypto
create extension if not exists pgcrypto with schema extensions;

-- mobile number (also the wallet number for GCash and PayMaya) and the practice bank account, one of each per customer
create table if not exists public.payment_accounts (
  user_id       uuid primary key references auth.users(id) on delete cascade,
  mobile        text unique,
  wallet_number text generated always as (mobile) stored,        -- always the same as mobile
  bank_name     text,
  bank_account  text unique,
  created_at    timestamptz not null default now()
);

-- practice money used by Digital Wallet, Bank Transfer, Credit Card and Debit Card checkout
-- (gcash_balance is the digital wallet balance, shared by GCash and PayMaya)
create table if not exists public.wallets (
  user_id        uuid primary key references public.profiles(id) on delete cascade,
  gcash_balance  numeric(14,2) not null default 0,
  bank_balance   numeric(14,2) not null default 0,
  created_at     timestamptz not null default now(),
  credit_balance numeric(14,2) not null default 0,
  debit_balance  numeric(14,2) not null default 0
);

-- PIN for Digital Wallet and Bank Transfer payments (stored hashed).
-- No policies on purpose: only place_order() and has_payment_pin() can use this table.
create table if not exists public.payment_pins (
  user_id    uuid primary key references auth.users(id) on delete cascade,
  pin_hash   text not null,
  updated_at timestamptz not null default now()
);

-- each signed-in customer's saved cart, so it follows them to another device
create table if not exists public.carts (
  user_id    uuid primary key references auth.users(id) on delete cascade,
  items      jsonb not null default '[]',
  updated_at timestamptz not null default now()
);

-- ---------- Catalog (shared: the portal edits it, the storefront reads it) ----------
create table if not exists public.suppliers (
  brand     text primary key,
  contact   text not null default '',
  phone     text not null default '',
  email     text not null default '',
  address   text not null default '',
  lead_days integer,
  terms     text not null default '',
  notes     text not null default ''
);

create table if not exists public.products (
  id          bigint primary key,
  sku         text unique,
  name        text not null unique,
  brand       text not null references public.suppliers(brand) on update cascade on delete restrict,
  cat         text not null,                 -- label shown in the portal, e.g. "Processors (CPU)"
  category    text not null,                 -- storefront group: Computer Components / Peripherals and Accessories / Computer Systems
  subcategory text not null,                 -- storefront type, e.g. "Processors"
  price       numeric(12,2) not null default 0,
  old_price   numeric(12,2) not null default 0,
  stock       integer not null default 0,
  upd         bigint,
  c           jsonb
);
create index if not exists products_brand_idx on public.products(brand);

-- ---------- Orders (placed on the storefront, handled in the portal) ----------
create table if not exists public.orders (
  no       bigint primary key,               -- shown as ZPU-<no> in both apps
  ref      text unique,
  user_id  uuid references public.profiles(id) on delete set null,
  customer text not null,
  email    text,
  phone    text,
  address  text,
  pay      text not null,
  total    numeric(12,2) not null default 0,
  status   text not null default 'Pending',
  ts       bigint not null,
  items    jsonb not null default '[]'
);
create index if not exists orders_user_idx on public.orders(user_id);

-- history of each order's status changes, written automatically by a trigger
create table if not exists public.order_updates (
  id       bigint generated always as identity primary key,
  order_no bigint not null references public.orders(no) on delete cascade,
  status   text not null,
  note     text,
  by_name  text,
  ts       bigint not null default ((extract(epoch from now()) * 1000)::bigint)
);

-- ---------- Portal data ----------
create table if not exists public.purchase_orders (
  no          bigint primary key,
  brand       text not null references public.suppliers(brand) on update cascade on delete restrict,
  items       jsonb not null default '[]',
  total       numeric(14,2) not null default 0,
  status      text not null default 'Ordered',
  ts          bigint not null,
  eta         bigint,
  received_ts bigint,
  note        text not null default ''
);
create index if not exists purchase_orders_brand_idx on public.purchase_orders(brand);

create table if not exists public.jobs (            -- build service
  no   bigint primary key,
  data jsonb not null
);
create table if not exists public.stock_adjustments (
  id         bigint generated always as identity primary key,
  name       text,
  delta      integer,
  reason     text,
  by_name    text,
  ts         bigint,
  product_id bigint references public.products(id) on delete set null,   -- filled automatically
  user_id    uuid   references public.profiles(id) on delete set null     -- filled automatically
);
create index if not exists stock_adjustments_product_idx on public.stock_adjustments(product_id);
create index if not exists stock_adjustments_user_idx    on public.stock_adjustments(user_id);
create table if not exists public.audit_logs (
  id        bigint generated always as identity primary key,
  user_name text,
  action    text,
  record    text,
  ts        bigint,
  user_id   uuid references public.profiles(id) on delete set null       -- filled automatically
);
create index if not exists audit_logs_user_idx on public.audit_logs(user_id);
create table if not exists public.app_settings (
  id    integer primary key check (id = 1),
  value jsonb not null default '{}'
);
insert into public.app_settings (id, value) values (1, '{"threshold":5,"emailAlerts":true,"orderAlerts":true}')
on conflict (id) do nothing;

-- =====================================================================
-- Functions
-- (the Supabase helper rls_auto_enable() is created by Supabase itself, so it is not repeated here)
-- =====================================================================


CREATE OR REPLACE FUNCTION public.admin_set_active(p_email text, p_active boolean)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not public.is_admin() then raise exception 'Only an admin can do this.'; end if;
  update profiles set active = p_active where lower(email) = lower(p_email);
  if not found then raise exception 'Account not found.'; end if;
end $function$;

CREATE OR REPLACE FUNCTION public.admin_set_role(p_email text, p_role text, p_name text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not public.is_admin() then raise exception 'Only an admin can do this.'; end if;
  if p_role not in ('customer','staff','admin') then raise exception 'Unknown role.'; end if;
  update profiles set role = p_role, active = true, full_name = coalesce(nullif(p_name,''), full_name)
   where lower(email) = lower(p_email);
  if not found then raise exception 'Account not found.'; end if;
end $function$;

CREATE OR REPLACE FUNCTION public.assign_bank_account()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  banks text[] := array['BDO','BPI','China Bank','RCBC'];
  n text;
begin
  if new.bank_account is null then
    loop
      n := (100000000000 + floor(random() * 900000000000))::bigint::text;
      exit when not exists (select 1 from public.payment_accounts where bank_account = n);
    end loop;
    new.bank_account := n;
    new.bank_name := banks[1 + floor(random() * array_length(banks, 1))::int];
  end if;
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.cancel_my_order(p_no bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_order public.orders%rowtype;
  v_name  text;
  v_item  jsonb;
  v_now   bigint := (extract(epoch from now()) * 1000)::bigint;
begin
  if auth.uid() is null then
    raise exception 'Please sign in first.';
  end if;

  select * into v_order from public.orders where no = p_no and user_id = auth.uid() for update;
  if not found then
    raise exception 'Order not found.';
  end if;
  if v_order.status = 'Cancelled' then
    raise exception 'This order is already cancelled.';
  end if;
  if v_order.status not in ('Pending', 'Processing') then
    raise exception 'This order is already out for delivery or completed, so it can no longer be cancelled. Please contact the store.';
  end if;

  -- put the products back in stock
  for v_item in select value from jsonb_array_elements(coalesce(v_order.items, '[]'::jsonb)) loop
    update public.products
       set stock = stock + coalesce((v_item->>'q')::int, 0), upd = v_now
     where id = (v_item->>'pid')::bigint;
  end loop;

  -- this also logs the update and refunds a paid order (existing triggers)
  update public.orders set status = 'Cancelled' where no = p_no;

  select full_name into v_name from public.profiles where id = auth.uid();
  insert into public.audit_logs (user_name, action, record, ts)
  values (coalesce(v_name, 'Customer'), 'Order cancelled by customer', '#ZPU-' || p_no, v_now);

  return jsonb_build_object('ok', true, 'refunded', coalesce(v_order.pay, '') like '%(Paid)%');
end $function$;

CREATE OR REPLACE FUNCTION public.confirm_my_order_received(p_no bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_status text;
begin
  select status into v_status
  from public.orders
  where no = p_no and user_id = auth.uid()
  for update;

  if not found then
    raise exception 'Order not found';
  end if;

  if v_status <> 'Out for delivery' then
    raise exception 'This order is not out for delivery yet';
  end if;

  update public.orders set status = 'Completed' where no = p_no and user_id = auth.uid();

  return jsonb_build_object('ok', true);
end;
$function$;

CREATE OR REPLACE FUNCTION public.create_wallet()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  insert into public.wallets (user_id, gcash_balance, bank_balance, credit_balance, debit_balance)
  values (new.id, public.random_balance(), public.random_balance(), public.random_balance(), public.random_balance())
  on conflict (user_id) do nothing;
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.ensure_supplier()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  insert into public.suppliers (brand) values (new.brand) on conflict (brand) do nothing;
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.fill_adjustment_links()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  new.user_id := coalesce(new.user_id, auth.uid());
  if new.product_id is null then
    select id into new.product_id from public.products where name = new.name;
  end if;
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.fill_audit_user()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  new.user_id := coalesce(new.user_id, auth.uid());
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.handle_new_user()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare m text := regexp_replace(coalesce(new.raw_user_meta_data->>'mobile', ''), '[^0-9]', '', 'g');
begin
  if m !~ '^09[0-9]{9}$' then m := null; end if;
  insert into public.profiles (id, email, full_name)
  values (new.id, lower(new.email), coalesce(nullif(new.raw_user_meta_data->>'full_name',''), split_part(new.email,'@',1)))
  on conflict (id) do nothing;
  begin
    insert into public.payment_accounts (user_id, mobile) values (new.id, m) on conflict (user_id) do nothing;
  exception when unique_violation then
    insert into public.payment_accounts (user_id) values (new.id) on conflict (user_id) do nothing;
  end;
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.has_payment_pin()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (select 1 from public.payment_pins where user_id = auth.uid());
$function$;

CREATE OR REPLACE FUNCTION public.is_admin()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (select 1 from public.profiles where id = auth.uid() and role = 'admin' and active);
$function$;

CREATE OR REPLACE FUNCTION public.is_staff()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (select 1 from public.profiles where id = auth.uid() and role in ('staff','admin') and active);
$function$;

CREATE OR REPLACE FUNCTION public.log_order_update()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare who text; msg text;
begin
  if tg_op = 'INSERT' then
    insert into public.order_updates (order_no, status, note, by_name, ts)
    values (new.no, new.status, 'Order placed', coalesce((select full_name from public.profiles where id = new.user_id), 'Customer'), new.ts);
  elsif new.status is distinct from old.status then
    select full_name into who from public.profiles where id = auth.uid();
    msg := case new.status
      when 'Processing'       then 'We are preparing your order'
      when 'Out for delivery' then 'Your order is on its way'
      when 'Completed'        then 'Order delivered'
      when 'Cancelled'        then 'Order cancelled'
      else null end;
    insert into public.order_updates (order_no, status, note, by_name) values (new.no, new.status, msg, coalesce(who, 'Staff'));
  end if;
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.mobile_available(p_mobile text)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select not exists (select 1 from public.payment_accounts where mobile = regexp_replace(coalesce(p_mobile, ''), '[^0-9]', '', 'g'));
$function$;

CREATE OR REPLACE FUNCTION public.place_order(p_name text, p_email text, p_phone text, p_address text, p_payment text, p_items jsonb, p_bank text DEFAULT NULL::text, p_account text DEFAULT NULL::text, p_pin text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_line jsonb; v_part jsonb; v_prod record; v_no bigint; v_total numeric := 0;
  v_items jsonb := '[]'::jsonb; v_qty int; v_pq int; v_price numeric; v_name text;
  v_method text; v_pay text; v_hash text; v_label text; v_acct text; v_prof record; v_phone text; v_bank text;
  v_ts bigint := (extract(epoch from now()) * 1000)::bigint;
begin
  if auth.uid() is null then
    raise exception 'Please sign in or create an account to place an order.';
  end if;
  if coalesce(trim(p_name),'') = '' or coalesce(trim(p_phone),'') = '' or coalesce(trim(p_address),'') = '' then
    raise exception 'Please fill in your name, mobile number and delivery address.';
  end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then
    raise exception 'Your cart is empty.';
  end if;

  -- one mobile number per account: it is saved with the first order and must be used from then on
  insert into payment_accounts (user_id) values (auth.uid()) on conflict (user_id) do nothing;
  select mobile, bank_name, bank_account into v_prof from payment_accounts where user_id = auth.uid();
  v_phone := regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g');
  if v_phone !~ '^09[0-9]{9}$' then
    raise exception 'Please enter an 11-digit mobile number that starts with 09.';
  end if;
  if v_prof.mobile is not null and v_prof.mobile <> v_phone then
    raise exception 'Please use the mobile number registered to your account.';
  end if;
  if v_prof.mobile is null then
    begin
      update payment_accounts set mobile = v_phone where user_id = auth.uid();
    exception when unique_violation then
      raise exception 'That mobile number is already used by another account.';
    end;
  end if;

  for v_line in select * from jsonb_array_elements(p_items) loop
    v_qty := greatest(1, coalesce((v_line->>'qty')::int, 1));
    if v_line ? 'parts' then
      v_price := 0;
      for v_part in select * from jsonb_array_elements(v_line->'parts') loop
        v_pq := greatest(1, coalesce((v_part->>'qty')::int, 1));
        update products set stock = stock - v_pq * v_qty, upd = v_ts
         where id = (v_part->>'pid')::bigint and stock >= v_pq * v_qty and price > 0
         returning name, price into v_prod;
        if not found then
          select name into v_name from products where id = (v_part->>'pid')::bigint;
          raise exception 'Not enough stock for %.', coalesce(v_name, 'one of the parts');
        end if;
        v_price := v_price + v_prod.price * v_pq;
      end loop;
      v_items := v_items || jsonb_build_object('name', coalesce(nullif(v_line->>'name',''), 'Custom PC Build'), 'q', v_qty, 'price', v_price);
      v_total := v_total + v_price * v_qty;
    else
      update products set stock = stock - v_qty, upd = v_ts
       where id = (v_line->>'pid')::bigint and stock >= v_qty and price > 0
       returning id, name, price into v_prod;
      if not found then
        select name into v_name from products where id = (v_line->>'pid')::bigint;
        raise exception 'Not enough stock for %.', coalesce(v_name, 'an item in your cart');
      end if;
      v_items := v_items || jsonb_build_object('pid', v_prod.id, 'name', v_prod.name, 'q', v_qty, 'price', v_prod.price);
      v_total := v_total + v_prod.price * v_qty;
    end if;
  end loop;

  -- payment: Cash on Delivery, Digital Wallet (GCash, PayMaya), Bank Transfer (BDO, BPI, China Bank, RCBC),
  -- Credit Card or Debit Card (the card's bank, in p_bank: BDO, BPI, RCBC or China Bank)
  v_pay := trim(coalesce(p_payment, ''));
  v_method := case
    when v_pay in ('GCash', 'PayMaya') then 'wallet'
    when v_pay in ('BDO', 'BPI', 'China Bank', 'RCBC') then 'bank'
    when v_pay = 'Credit Card' then 'credit'
    when v_pay = 'Debit Card' then 'debit'
    when v_pay = 'Cash on Delivery' then 'cod'
    else null end;
  if v_method is null then
    raise exception 'Please choose a valid payment method.';
  end if;
  v_acct := regexp_replace(coalesce(p_account, ''), '[^0-9]', '', 'g');
  if v_method = 'wallet' and v_acct <> v_phone then
    raise exception 'The wallet number must be the mobile number registered to your account.';
  end if;
  if v_method = 'bank' then
    -- any bank account number is accepted (practice payment, no real check)
    if v_acct !~ '^[0-9]{4,10}$' then
      raise exception 'Please enter a valid bank account number (4 to 10 digits).';
    end if;
  end if;
  if v_method in ('credit', 'debit') then
    v_bank := trim(coalesce(p_bank, ''));
    if v_bank not in ('BDO', 'BPI', 'RCBC', 'China Bank') then
      raise exception 'Please choose the bank of your card (BDO, BPI, RCBC or China Bank).';
    end if;
    -- any card number is accepted, same as a bank account number (practice payment, no real check)
    if v_acct !~ '^[0-9]{4,10}$' then
      raise exception 'Please enter a valid card number (4 to 10 digits).';
    end if;
  end if;
  -- only the last 4 digits are kept on the order, so staff can tell payments apart
  v_label := case v_method
    when 'cod' then 'Cash on Delivery'
    when 'credit' then 'Credit Card - ' || v_bank || ' (Paid) ••' || right(v_acct, 4)
    when 'debit' then 'Debit Card - ' || v_bank || ' (Paid) ••' || right(v_acct, 4)
    else v_pay || ' (Paid) ••' || right(v_acct, 4) end;

  if v_method <> 'cod' then
    -- payment PIN: any PIN is accepted (practice payment, no real check).
    -- The first PIN is still saved, but it is no longer compared on later payments.
    if coalesce(p_pin, '') !~ '^[0-9]{4,6}$' then
      raise exception 'Enter your PIN (4 to 6 digits).';
    end if;
    select pin_hash into v_hash from payment_pins where user_id = auth.uid();
    if v_hash is null then
      insert into payment_pins (user_id, pin_hash) values (auth.uid(), extensions.crypt(p_pin, extensions.gen_salt('bf')));
    end if;
    insert into wallets (user_id, gcash_balance, bank_balance, credit_balance, debit_balance)
    values (auth.uid(), public.random_balance(), public.random_balance(), public.random_balance(), public.random_balance())
    on conflict (user_id) do nothing;
    if v_method = 'wallet' then
      update wallets set gcash_balance = gcash_balance - v_total where user_id = auth.uid() and gcash_balance >= v_total;
    elsif v_method = 'credit' then
      update wallets set credit_balance = credit_balance - v_total where user_id = auth.uid() and credit_balance >= v_total;
    elsif v_method = 'debit' then
      update wallets set debit_balance = debit_balance - v_total where user_id = auth.uid() and debit_balance >= v_total;
    else
      update wallets set bank_balance = bank_balance - v_total where user_id = auth.uid() and bank_balance >= v_total;
    end if;
    if not found then raise exception 'Not enough funds in this payment account for this order.'; end if;
  end if;

  perform pg_advisory_xact_lock(4242);
  select coalesce(max(no), 1000) + 1 into v_no from orders;
  insert into orders (no, ref, user_id, customer, email, phone, address, pay, total, status, ts, items)
  values (v_no, 'ZPU-' || v_no, auth.uid(), trim(p_name), lower(trim(coalesce(p_email,''))), v_phone, trim(p_address),
          v_label, v_total, 'Pending', v_ts, v_items);

  return jsonb_build_object('no', v_no, 'ref', 'ZPU-' || v_no, 'total', v_total, 'pay', v_label);
end $function$;

CREATE OR REPLACE FUNCTION public.random_balance()
 RETURNS numeric
 LANGUAGE sql
AS $function$
  select (round((250000 + random() * 100000) / 100) * 100)::numeric;
$function$;

CREATE OR REPLACE FUNCTION public.refund_cancelled_order()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if new.status = 'Cancelled' and old.status is distinct from 'Cancelled' and new.user_id is not null then
    if new.pay ~ '^(GCash|PayMaya|Zoltix Pay|Vexa Pay) \(Paid\)' then
      update wallets set gcash_balance = gcash_balance + new.total where user_id = new.user_id;
    elsif new.pay ~ '^Credit Card - .* \(Paid\)' then
      update wallets set credit_balance = credit_balance + new.total where user_id = new.user_id;
    elsif new.pay ~ '^Debit Card - .* \(Paid\)' then
      update wallets set debit_balance = debit_balance + new.total where user_id = new.user_id;
    elsif new.pay ~ '^(BDO|BPI|China Bank|RCBC|Zentora Bank|Veltrix Bank|Qorvane Bank) \(Paid\)' or new.pay like 'Bank Transfer%(Paid)%' then
      update wallets set bank_balance = bank_balance + new.total where user_id = new.user_id;
    end if;
  end if;
  return new;
end $function$;

-- =====================================================================
-- Triggers
-- =====================================================================
drop trigger if exists on_auth_user_created     on auth.users;
drop trigger if exists on_payment_account_bank  on public.payment_accounts;
drop trigger if exists on_profile_wallet        on public.profiles;
drop trigger if exists orders_log_update        on public.orders;
drop trigger if exists orders_refund            on public.orders;
drop trigger if exists products_ensure_supplier on public.products;
drop trigger if exists po_ensure_supplier       on public.purchase_orders;
drop trigger if exists stock_adjustments_fill   on public.stock_adjustments;
drop trigger if exists audit_logs_fill          on public.audit_logs;

create trigger on_auth_user_created     after insert on auth.users                 for each row execute function public.handle_new_user();
create trigger on_payment_account_bank  before insert on public.payment_accounts   for each row execute function public.assign_bank_account();
create trigger on_profile_wallet        after insert on public.profiles            for each row execute function public.create_wallet();
create trigger orders_log_update        after insert or update of status on public.orders for each row execute function public.log_order_update();
create trigger orders_refund            after update of status on public.orders    for each row execute function public.refund_cancelled_order();
create trigger products_ensure_supplier before insert or update of brand on public.products        for each row execute function public.ensure_supplier();
create trigger po_ensure_supplier       before insert or update of brand on public.purchase_orders for each row execute function public.ensure_supplier();
create trigger stock_adjustments_fill   before insert on public.stock_adjustments  for each row execute function public.fill_adjustment_links();
create trigger audit_logs_fill          before insert on public.audit_logs         for each row execute function public.fill_audit_user();

-- accounts that already exist (only matters if auth.users is not empty)
insert into public.profiles (id, email, full_name)
select id, lower(email), coalesce(nullif(raw_user_meta_data->>'full_name',''), split_part(email,'@',1)) from auth.users
on conflict (id) do nothing;
insert into public.payment_accounts (user_id) select id from public.profiles on conflict (user_id) do nothing;
insert into public.wallets (user_id, gcash_balance, bank_balance, credit_balance, debit_balance)
select id, public.random_balance(), public.random_balance(), public.random_balance(), public.random_balance() from public.profiles on conflict (user_id) do nothing;

-- =====================================================================
-- Security (Row Level Security)
-- =====================================================================
alter table public.profiles          enable row level security;
alter table public.payment_accounts  enable row level security;
alter table public.wallets           enable row level security;
alter table public.products          enable row level security;
alter table public.orders            enable row level security;
alter table public.order_updates     enable row level security;
alter table public.suppliers         enable row level security;
alter table public.purchase_orders   enable row level security;
alter table public.jobs              enable row level security;
alter table public.stock_adjustments enable row level security;
alter table public.audit_logs        enable row level security;
alter table public.app_settings      enable row level security;
alter table public.carts             enable row level security;
alter table public.payment_pins      enable row level security;   -- no policies: not readable from the browser

drop policy if exists profiles_self   on public.profiles;
drop policy if exists profiles_admin  on public.profiles;
create policy profiles_self  on public.profiles for select using (id = auth.uid());
create policy profiles_admin on public.profiles for select using (public.is_admin());

-- payment accounts and wallets: customers can only read their own; changes happen only through the functions above
drop policy if exists payment_accounts_own   on public.payment_accounts;
drop policy if exists payment_accounts_staff on public.payment_accounts;
create policy payment_accounts_own   on public.payment_accounts for select to authenticated using (user_id = auth.uid());
create policy payment_accounts_staff on public.payment_accounts for select to authenticated using (public.is_staff());

drop policy if exists wallets_own   on public.wallets;
drop policy if exists wallets_staff on public.wallets;
create policy wallets_own   on public.wallets for select to authenticated using (user_id = auth.uid());
create policy wallets_staff on public.wallets for select to authenticated using (public.is_staff());

-- carts: each customer can read and change only their own cart
drop policy if exists carts_own on public.carts;
create policy carts_own on public.carts for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());

-- products: everyone can browse, only staff can change
drop policy if exists products_read  on public.products;
drop policy if exists products_write on public.products;
create policy products_read  on public.products for select to anon, authenticated using (true);
create policy products_write on public.products for all to authenticated using (public.is_staff()) with check (public.is_staff());

-- orders: customers see their own, staff see and manage all. Customers create orders only through place_order().
drop policy if exists orders_own   on public.orders;
drop policy if exists orders_staff on public.orders;
create policy orders_own   on public.orders for select to authenticated using (user_id = auth.uid());
create policy orders_staff on public.orders for all    to authenticated using (public.is_staff()) with check (public.is_staff());

drop policy if exists order_updates_own   on public.order_updates;
drop policy if exists order_updates_staff on public.order_updates;
create policy order_updates_own   on public.order_updates for select to authenticated
  using (exists (select 1 from public.orders o where o.no = order_updates.order_no and o.user_id = auth.uid()));
create policy order_updates_staff on public.order_updates for select to authenticated using (public.is_staff());

drop policy if exists suppliers_admin on public.suppliers;
drop policy if exists po_admin        on public.purchase_orders;
create policy suppliers_admin on public.suppliers       for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy po_admin        on public.purchase_orders for all to authenticated using (public.is_admin()) with check (public.is_admin());

drop policy if exists jobs_staff on public.jobs;
drop policy if exists adj_staff  on public.stock_adjustments;
drop policy if exists logs_staff on public.audit_logs;
create policy jobs_staff on public.jobs              for all to authenticated using (public.is_staff()) with check (public.is_staff());
create policy adj_staff  on public.stock_adjustments for all to authenticated using (public.is_staff()) with check (public.is_staff());
create policy logs_staff on public.audit_logs        for all to authenticated using (public.is_staff()) with check (public.is_staff());

drop policy if exists settings_read  on public.app_settings;
drop policy if exists settings_admin on public.app_settings;
create policy settings_read  on public.app_settings for select to authenticated using (public.is_staff());
create policy settings_admin on public.app_settings for all    to authenticated using (public.is_admin()) with check (public.is_admin());

-- =====================================================================
-- Who may call what (read from the live project on 2026-12-09)
-- Supabase already lets the anon and authenticated roles use every table and function in the
-- public schema; row-level security and the checks inside each function decide what they can really do.
-- The lines below only matter if a project has those default permissions turned off.
-- =====================================================================
grant execute on function public.place_order(text,text,text,text,text,jsonb,text,text,text) to anon, authenticated;
grant execute on function public.mobile_available(text)                                      to anon, authenticated;
grant execute on function public.has_payment_pin()                                           to anon, authenticated;
grant execute on function public.admin_set_role(text,text,text)                              to authenticated;
grant execute on function public.admin_set_active(text,boolean)                              to authenticated;
-- customers cancel an order that is still Pending or Processing, or confirm that an order out for delivery has arrived
revoke execute on function public.cancel_my_order(bigint)           from public;
revoke execute on function public.confirm_my_order_received(bigint) from public;
grant  execute on function public.cancel_my_order(bigint)           to authenticated;
grant  execute on function public.confirm_my_order_received(bigint) to anon, authenticated;

-- =====================================================================
-- Live updates (new orders and stock changes appear without refreshing)
-- =====================================================================
do $$
declare t text;
begin
  foreach t in array array['products','orders','order_updates','purchase_orders','suppliers','jobs','stock_adjustments','audit_logs','app_settings'] loop
    begin
      execute format('alter publication supabase_realtime add table public.%I', t);
    exception when duplicate_object then null;
    end;
  end loop;
end $$;
