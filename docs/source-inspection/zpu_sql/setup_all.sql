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

-- Products: 548 models (catalog + storefront systems). Prices and units are starting values; edit them in the portal.
insert into public.products (id, sku, name, brand, cat, category, subcategory, price, old_price, stock, upd, c) values
(1001,'ZPU-CPU-0001','ZAVYRON Core X3-100','ZAVYRON','Processors (CPU)','Computer Components','Processors',4490,0,27,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1002,'ZPU-CPU-0002','ZAVYRON Core X3-200','ZAVYRON','Processors (CPU)','Computer Components','Processors',4990,0,20,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1003,'ZPU-CPU-0003','ZAVYRON Core X5-100','ZAVYRON','Processors (CPU)','Computer Components','Processors',8490,0,7,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1004,'ZPU-CPU-0004','ZAVYRON Core X5-200','ZAVYRON','Processors (CPU)','Computer Components','Processors',9490,0,21,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1005,'ZPU-CPU-0005','ZAVYRON Core X7-100','ZAVYRON','Processors (CPU)','Computer Components','Processors',14490,0,22,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1006,'ZPU-CPU-0006','ZAVYRON Core X7-200','ZAVYRON','Processors (CPU)','Computer Components','Processors',16190,0,0,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1007,'ZPU-CPU-0007','ZAVYRON Core X9-100','ZAVYRON','Processors (CPU)','Computer Components','Processors',21990,0,9,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1008,'ZPU-CPU-0008','ZAVYRON Core X9-200','ZAVYRON','Processors (CPU)','Computer Components','Processors',24590,0,12,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1009,'ZPU-CPU-0009','ZAVYRON Core Z12-100','ZAVYRON','Processors (CPU)','Computer Components','Processors',31990,0,7,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1010,'ZPU-CPU-0010','ZAVYRON Core Z12-200','ZAVYRON','Processors (CPU)','Computer Components','Processors',35790,0,11,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1011,'ZPU-CPU-0011','ZENTOVA Prime P3-110','ZENTOVA','Processors (CPU)','Computer Components','Processors',4690,0,15,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1012,'ZPU-CPU-0012','ZENTOVA Prime P3-210','ZENTOVA','Processors (CPU)','Computer Components','Processors',5290,0,0,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1013,'ZPU-CPU-0013','ZENTOVA Prime P5-110','ZENTOVA','Processors (CPU)','Computer Components','Processors',8890,0,12,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1014,'ZPU-CPU-0014','ZENTOVA Prime P5-210','ZENTOVA','Processors (CPU)','Computer Components','Processors',9990,0,13,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1015,'ZPU-CPU-0015','ZENTOVA Prime P7-110','ZENTOVA','Processors (CPU)','Computer Components','Processors',15190,0,23,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1016,'ZPU-CPU-0016','ZENTOVA Prime P7-210','ZENTOVA','Processors (CPU)','Computer Components','Processors',17090,0,21,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1017,'ZPU-CPU-0017','ZENTOVA Prime P9-110','ZENTOVA','Processors (CPU)','Computer Components','Processors',23090,0,12,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1018,'ZPU-CPU-0018','ZENTOVA Prime P9-210','ZENTOVA','Processors (CPU)','Computer Components','Processors',25890,0,6,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1019,'ZPU-CPU-0019','ZENTOVA Prime P12-110','ZENTOVA','Processors (CPU)','Computer Components','Processors',33590,0,10,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1020,'ZPU-CPU-0020','ZENTOVA Prime P12-210','ZENTOVA','Processors (CPU)','Computer Components','Processors',37590,0,0,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1021,'ZPU-CPU-0021','ZYKRON Titan T3-120','ZYKRON','Processors (CPU)','Computer Components','Processors',4290,0,10,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1022,'ZPU-CPU-0022','ZYKRON Titan T3-220','ZYKRON','Processors (CPU)','Computer Components','Processors',4790,0,5,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1023,'ZPU-CPU-0023','ZYKRON Titan T5-120','ZYKRON','Processors (CPU)','Computer Components','Processors',8190,0,10,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1024,'ZPU-CPU-0024','ZYKRON Titan T5-220','ZYKRON','Processors (CPU)','Computer Components','Processors',9090,0,26,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1025,'ZPU-CPU-0025','ZYKRON Titan T7-120','ZYKRON','Processors (CPU)','Computer Components','Processors',13890,0,6,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1026,'ZPU-CPU-0026','ZYKRON Titan T7-220','ZYKRON','Processors (CPU)','Computer Components','Processors',15590,0,12,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1027,'ZPU-CPU-0027','ZYKRON Titan T9-120','ZYKRON','Processors (CPU)','Computer Components','Processors',21090,0,18,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1028,'ZPU-CPU-0028','ZYKRON Titan T9-220','ZYKRON','Processors (CPU)','Computer Components','Processors',23690,0,0,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1029,'ZPU-CPU-0029','ZYKRON Titan T12-120','ZYKRON','Processors (CPU)','Computer Components','Processors',30690,0,12,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1030,'ZPU-CPU-0030','ZYKRON Titan T12-220','ZYKRON','Processors (CPU)','Computer Components','Processors',34390,0,13,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1031,'ZPU-GPU-0031','ZQORIX Vision VZ-160','ZQORIX','Graphics Cards (GPU)','Computer Components','Graphics Cards',7490,0,17,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1032,'ZPU-GPU-0032','ZQORIX Vision VZ-180','ZQORIX','Graphics Cards (GPU)','Computer Components','Graphics Cards',13990,0,10,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1033,'ZPU-GPU-0033','ZQORIX Vision VZ-260','ZQORIX','Graphics Cards (GPU)','Computer Components','Graphics Cards',20490,0,2,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1034,'ZPU-GPU-0034','ZQORIX Vision VZ-360','ZQORIX','Graphics Cards (GPU)','Computer Components','Graphics Cards',26990,0,8,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1035,'ZPU-GPU-0035','ZQORIX Vision VZ-460','ZQORIX','Graphics Cards (GPU)','Computer Components','Graphics Cards',33490,0,15,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1036,'ZPU-GPU-0036','ZQORIX Vision VZ-560','ZQORIX','Graphics Cards (GPU)','Computer Components','Graphics Cards',39990,0,6,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1037,'ZPU-GPU-0037','ZQORIX Vision VZ-660','ZQORIX','Graphics Cards (GPU)','Computer Components','Graphics Cards',46490,0,6,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1038,'ZPU-GPU-0038','ZQORIX Vision VZ-760','ZQORIX','Graphics Cards (GPU)','Computer Components','Graphics Cards',52990,0,10,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1039,'ZPU-GPU-0039','ZQORIX Vision VZ-860','ZQORIX','Graphics Cards (GPU)','Computer Components','Graphics Cards',59490,0,10,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1040,'ZPU-GPU-0040','ZQORIX Vision VZ-960','ZQORIX','Graphics Cards (GPU)','Computer Components','Graphics Cards',65990,0,7,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1041,'ZPU-GPU-0041','ZENQORA Phantom QX-150','ZENQORA','Graphics Cards (GPU)','Computer Components','Graphics Cards',7890,0,19,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1042,'ZPU-GPU-0042','ZENQORA Phantom QX-250','ZENQORA','Graphics Cards (GPU)','Computer Components','Graphics Cards',14690,0,25,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1043,'ZPU-GPU-0043','ZENQORA Phantom QX-350','ZENQORA','Graphics Cards (GPU)','Computer Components','Graphics Cards',21490,0,15,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1044,'ZPU-GPU-0044','ZENQORA Phantom QX-450','ZENQORA','Graphics Cards (GPU)','Computer Components','Graphics Cards',28390,0,13,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1045,'ZPU-GPU-0045','ZENQORA Phantom QX-550','ZENQORA','Graphics Cards (GPU)','Computer Components','Graphics Cards',35190,0,10,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1046,'ZPU-GPU-0046','ZENQORA Phantom QX-650','ZENQORA','Graphics Cards (GPU)','Computer Components','Graphics Cards',41990,0,8,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1047,'ZPU-GPU-0047','ZENQORA Phantom QX-750','ZENQORA','Graphics Cards (GPU)','Computer Components','Graphics Cards',48790,0,16,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1048,'ZPU-GPU-0048','ZENQORA Phantom QX-850','ZENQORA','Graphics Cards (GPU)','Computer Components','Graphics Cards',55590,0,15,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1049,'ZPU-GPU-0049','ZENQORA Phantom QX-950','ZENQORA','Graphics Cards (GPU)','Computer Components','Graphics Cards',62490,0,11,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1050,'ZPU-GPU-0050','ZENQORA Phantom QX-1050','ZENQORA','Graphics Cards (GPU)','Computer Components','Graphics Cards',69290,0,12,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1051,'ZPU-GPU-0051','ZYVEXA Nova NX-140','ZYVEXA','Graphics Cards (GPU)','Computer Components','Graphics Cards',7190,0,26,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1052,'ZPU-GPU-0052','ZYVEXA Nova NX-240','ZYVEXA','Graphics Cards (GPU)','Computer Components','Graphics Cards',13390,0,7,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1053,'ZPU-GPU-0053','ZYVEXA Nova NX-340','ZYVEXA','Graphics Cards (GPU)','Computer Components','Graphics Cards',19690,0,0,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1054,'ZPU-GPU-0054','ZYVEXA Nova NX-440','ZYVEXA','Graphics Cards (GPU)','Computer Components','Graphics Cards',25890,0,15,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1055,'ZPU-GPU-0055','ZYVEXA Nova NX-540','ZYVEXA','Graphics Cards (GPU)','Computer Components','Graphics Cards',32190,0,10,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1056,'ZPU-GPU-0056','ZYVEXA Nova NX-640','ZYVEXA','Graphics Cards (GPU)','Computer Components','Graphics Cards',38390,0,11,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1057,'ZPU-GPU-0057','ZYVEXA Nova NX-740','ZYVEXA','Graphics Cards (GPU)','Computer Components','Graphics Cards',44590,0,9,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1058,'ZPU-GPU-0058','ZYVEXA Nova NX-840','ZYVEXA','Graphics Cards (GPU)','Computer Components','Graphics Cards',50890,0,18,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1059,'ZPU-GPU-0059','ZYVEXA Nova NX-940','ZYVEXA','Graphics Cards (GPU)','Computer Components','Graphics Cards',57090,0,10,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1060,'ZPU-GPU-0060','ZYVEXA Nova NX-1040','ZYVEXA','Graphics Cards (GPU)','Computer Components','Graphics Cards',63390,0,7,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1061,'ZPU-RAM-0061','ZELVORA DDR4 8GB-2400','ZELVORA','Memory (RAM)','Computer Components','Memory',1790,0,3,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1062,'ZPU-RAM-0062','ZELVORA DDR4 8GB-3200','ZELVORA','Memory (RAM)','Computer Components','Memory',1990,0,7,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1063,'ZPU-RAM-0063','ZELVORA DDR4 16GB-2666','ZELVORA','Memory (RAM)','Computer Components','Memory',3290,0,24,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1064,'ZPU-RAM-0064','ZELVORA DDR4 16GB-3200','ZELVORA','Memory (RAM)','Computer Components','Memory',3590,0,9,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1065,'ZPU-RAM-0065','ZELVORA DDR4 32GB-3200','ZELVORA','Memory (RAM)','Computer Components','Memory',6690,0,16,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1066,'ZPU-RAM-0066','ZELVORA DDR5 8GB-4800','ZELVORA','Memory (RAM)','Computer Components','Memory',2590,0,26,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1067,'ZPU-RAM-0067','ZELVORA DDR5 16GB-5200','ZELVORA','Memory (RAM)','Computer Components','Memory',4690,0,11,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1068,'ZPU-RAM-0068','ZELVORA DDR5 16GB-6000','ZELVORA','Memory (RAM)','Computer Components','Memory',4990,0,23,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1069,'ZPU-RAM-0069','ZELVORA DDR5 32GB-6000','ZELVORA','Memory (RAM)','Computer Components','Memory',9590,0,22,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1070,'ZPU-RAM-0070','ZELVORA DDR5 64GB-6400','ZELVORA','Memory (RAM)','Computer Components','Memory',18990,0,10,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1071,'ZPU-RAM-0071','ZYNCORE DDR4 8GB-2666','ZYNCORE','Memory (RAM)','Computer Components','Memory',1990,0,12,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1072,'ZPU-RAM-0072','ZYNCORE DDR4 8GB-3000','ZYNCORE','Memory (RAM)','Computer Components','Memory',2090,0,1,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1073,'ZPU-RAM-0073','ZYNCORE DDR4 16GB-2400','ZYNCORE','Memory (RAM)','Computer Components','Memory',3390,0,6,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1074,'ZPU-RAM-0074','ZYNCORE DDR4 16GB-3600','ZYNCORE','Memory (RAM)','Computer Components','Memory',3890,0,12,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1075,'ZPU-RAM-0075','ZYNCORE DDR4 32GB-3600','ZYNCORE','Memory (RAM)','Computer Components','Memory',7390,0,2,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1076,'ZPU-RAM-0076','ZYNCORE DDR5 8GB-5200','ZYNCORE','Memory (RAM)','Computer Components','Memory',2790,0,11,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1077,'ZPU-RAM-0077','ZYNCORE DDR5 16GB-4800','ZYNCORE','Memory (RAM)','Computer Components','Memory',4790,0,20,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1078,'ZPU-RAM-0078','ZYNCORE DDR5 16GB-5600','ZYNCORE','Memory (RAM)','Computer Components','Memory',5090,0,21,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1079,'ZPU-RAM-0079','ZYNCORE DDR5 32GB-6400','ZYNCORE','Memory (RAM)','Computer Components','Memory',10290,0,7,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1080,'ZPU-RAM-0080','ZYNCORE DDR5 64GB-6800','ZYNCORE','Memory (RAM)','Computer Components','Memory',20490,0,8,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1081,'ZPU-RAM-0081','ZEPTRIX DDR4 8GB-2133','ZEPTRIX','Memory (RAM)','Computer Components','Memory',1690,0,4,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1082,'ZPU-RAM-0082','ZEPTRIX DDR4 8GB-3600','ZEPTRIX','Memory (RAM)','Computer Components','Memory',1990,0,17,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1083,'ZPU-RAM-0083','ZEPTRIX DDR4 16GB-3000','ZEPTRIX','Memory (RAM)','Computer Components','Memory',3290,0,22,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1084,'ZPU-RAM-0084','ZEPTRIX DDR4 16GB-3200','ZEPTRIX','Memory (RAM)','Computer Components','Memory',3390,0,17,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1085,'ZPU-RAM-0085','ZEPTRIX DDR4 32GB-3000','ZEPTRIX','Memory (RAM)','Computer Components','Memory',6290,0,14,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1086,'ZPU-RAM-0086','ZEPTRIX DDR5 8GB-5600','ZEPTRIX','Memory (RAM)','Computer Components','Memory',2590,0,26,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1087,'ZPU-RAM-0087','ZEPTRIX DDR5 16GB-5200','ZEPTRIX','Memory (RAM)','Computer Components','Memory',4490,0,0,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1088,'ZPU-RAM-0088','ZEPTRIX DDR5 16GB-6400','ZEPTRIX','Memory (RAM)','Computer Components','Memory',4890,0,24,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1089,'ZPU-RAM-0089','ZEPTRIX DDR5 32GB-5600','ZEPTRIX','Memory (RAM)','Computer Components','Memory',8890,0,14,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1090,'ZPU-RAM-0090','ZEPTRIX DDR5 64GB-7200','ZEPTRIX','Memory (RAM)','Computer Components','Memory',19190,0,8,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1091,'ZPU-STO-0091','ZYNTARA SATA SSD 120GB','ZYNTARA','Storage Drives (SSD/HDD)','Computer Components','Storage',1090,0,21,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1092,'ZPU-STO-0092','ZYNTARA SATA SSD 240GB','ZYNTARA','Storage Drives (SSD/HDD)','Computer Components','Storage',1490,0,7,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1093,'ZPU-STO-0093','ZYNTARA SATA SSD 480GB','ZYNTARA','Storage Drives (SSD/HDD)','Computer Components','Storage',2390,0,8,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1094,'ZPU-STO-0094','ZYNTARA SATA SSD 500GB','ZYNTARA','Storage Drives (SSD/HDD)','Computer Components','Storage',2490,0,22,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1095,'ZPU-STO-0095','ZYNTARA SATA SSD 1TB','ZYNTARA','Storage Drives (SSD/HDD)','Computer Components','Storage',3790,0,9,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1096,'ZPU-STO-0096','ZYNTARA NVMe SSD 256GB','ZYNTARA','Storage Drives (SSD/HDD)','Computer Components','Storage',1790,0,14,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1097,'ZPU-STO-0097','ZYNTARA NVMe SSD 512GB','ZYNTARA','Storage Drives (SSD/HDD)','Computer Components','Storage',2890,0,1,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1098,'ZPU-STO-0098','ZYNTARA NVMe SSD 1TB','ZYNTARA','Storage Drives (SSD/HDD)','Computer Components','Storage',4790,0,0,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1099,'ZPU-STO-0099','ZYNTARA NVMe SSD 2TB','ZYNTARA','Storage Drives (SSD/HDD)','Computer Components','Storage',9190,0,14,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1100,'ZPU-STO-0100','ZYNTARA NVMe SSD 4TB','ZYNTARA','Storage Drives (SSD/HDD)','Computer Components','Storage',18490,0,2,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1101,'ZPU-STO-0101','ZUPHORIA SATA SSD 128GB','ZUPHORIA','Storage Drives (SSD/HDD)','Computer Components','Storage',1190,0,9,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1102,'ZPU-STO-0102','ZUPHORIA SATA SSD 256GB','ZUPHORIA','Storage Drives (SSD/HDD)','Computer Components','Storage',1690,0,28,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1103,'ZPU-STO-0103','ZUPHORIA SATA SSD 512GB','ZUPHORIA','Storage Drives (SSD/HDD)','Computer Components','Storage',2690,0,24,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1104,'ZPU-STO-0104','ZUPHORIA SATA SSD 1TB','ZUPHORIA','Storage Drives (SSD/HDD)','Computer Components','Storage',3990,0,17,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1105,'ZPU-STO-0105','ZUPHORIA SATA SSD 2TB','ZUPHORIA','Storage Drives (SSD/HDD)','Computer Components','Storage',7590,0,0,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1106,'ZPU-STO-0106','ZUPHORIA NVMe SSD 256GB','ZUPHORIA','Storage Drives (SSD/HDD)','Computer Components','Storage',1890,0,13,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1107,'ZPU-STO-0107','ZUPHORIA NVMe SSD 512GB','ZUPHORIA','Storage Drives (SSD/HDD)','Computer Components','Storage',2990,0,10,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1108,'ZPU-STO-0108','ZUPHORIA NVMe SSD 1TB','ZUPHORIA','Storage Drives (SSD/HDD)','Computer Components','Storage',4990,0,19,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1109,'ZPU-STO-0109','ZUPHORIA NVMe SSD 2TB','ZUPHORIA','Storage Drives (SSD/HDD)','Computer Components','Storage',9690,0,18,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1110,'ZPU-STO-0110','ZUPHORIA NVMe SSD 4TB','ZUPHORIA','Storage Drives (SSD/HDD)','Computer Components','Storage',19390,0,13,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1111,'ZPU-STO-0111','ZEVTRON HDD 500GB','ZEVTRON','Storage Drives (SSD/HDD)','Computer Components','Storage',1690,0,8,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1112,'ZPU-STO-0112','ZEVTRON HDD 1TB','ZEVTRON','Storage Drives (SSD/HDD)','Computer Components','Storage',2290,0,15,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1113,'ZPU-STO-0113','ZEVTRON HDD 2TB','ZEVTRON','Storage Drives (SSD/HDD)','Computer Components','Storage',3290,0,12,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1114,'ZPU-STO-0114','ZEVTRON HDD 3TB','ZEVTRON','Storage Drives (SSD/HDD)','Computer Components','Storage',4090,0,0,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1115,'ZPU-STO-0115','ZEVTRON HDD 4TB','ZEVTRON','Storage Drives (SSD/HDD)','Computer Components','Storage',5190,0,16,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1116,'ZPU-STO-0116','ZEVTRON NVMe SSD 256GB','ZEVTRON','Storage Drives (SSD/HDD)','Computer Components','Storage',1690,0,6,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1117,'ZPU-STO-0117','ZEVTRON NVMe SSD 512GB','ZEVTRON','Storage Drives (SSD/HDD)','Computer Components','Storage',2790,0,14,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1118,'ZPU-STO-0118','ZEVTRON NVMe SSD 1TB','ZEVTRON','Storage Drives (SSD/HDD)','Computer Components','Storage',4590,0,16,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1119,'ZPU-STO-0119','ZEVTRON NVMe SSD 2TB','ZEVTRON','Storage Drives (SSD/HDD)','Computer Components','Storage',8790,0,17,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1120,'ZPU-STO-0120','ZEVTRON NVMe SSD 4TB','ZEVTRON','Storage Drives (SSD/HDD)','Computer Components','Storage',17790,0,14,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1121,'ZPU-MOB-0121','ZORQEN A320M Basic','ZORQEN','Motherboards','Computer Components','Motherboards',2990,0,11,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1122,'ZPU-MOB-0122','ZORQEN A520M Prime','ZORQEN','Motherboards','Computer Components','Motherboards',4190,0,24,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1123,'ZPU-MOB-0123','ZORQEN B450M Core','ZORQEN','Motherboards','Computer Components','Motherboards',4790,0,21,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1124,'ZPU-MOB-0124','ZORQEN B550M Pro','ZORQEN','Motherboards','Computer Components','Motherboards',6490,0,4,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1125,'ZPU-MOB-0125','ZORQEN B650M Prime','ZORQEN','Motherboards','Computer Components','Motherboards',8790,0,0,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1126,'ZPU-MOB-0126','ZORQEN B650 Gaming','ZORQEN','Motherboards','Computer Components','Motherboards',11490,0,13,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1127,'ZPU-MOB-0127','ZORQEN X570 Pro','ZORQEN','Motherboards','Computer Components','Motherboards',13490,0,0,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1128,'ZPU-MOB-0128','ZORQEN X670 Elite','ZORQEN','Motherboards','Computer Components','Motherboards',17490,0,17,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1129,'ZPU-MOB-0129','ZORQEN Z790 Core','ZORQEN','Motherboards','Computer Components','Motherboards',15490,0,6,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1130,'ZPU-MOB-0130','ZORQEN Z890 Ultra','ZORQEN','Motherboards','Computer Components','Motherboards',20990,0,10,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1131,'ZPU-MOB-0131','ZENTRAVA A320M V1','ZENTRAVA','Motherboards','Computer Components','Motherboards',3190,0,11,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1132,'ZPU-MOB-0132','ZENTRAVA A520M V2','ZENTRAVA','Motherboards','Computer Components','Motherboards',4390,0,27,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1133,'ZPU-MOB-0133','ZENTRAVA B450M V3','ZENTRAVA','Motherboards','Computer Components','Motherboards',4990,0,18,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1134,'ZPU-MOB-0134','ZENTRAVA B550M V4','ZENTRAVA','Motherboards','Computer Components','Motherboards',6790,0,7,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1135,'ZPU-MOB-0135','ZENTRAVA B650M V5','ZENTRAVA','Motherboards','Computer Components','Motherboards',9190,0,18,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1136,'ZPU-MOB-0136','ZENTRAVA B650 Gaming V6','ZENTRAVA','Motherboards','Computer Components','Motherboards',12090,0,18,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1137,'ZPU-MOB-0137','ZENTRAVA X570 V7','ZENTRAVA','Motherboards','Computer Components','Motherboards',14190,0,8,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1138,'ZPU-MOB-0138','ZENTRAVA X670 V8','ZENTRAVA','Motherboards','Computer Components','Motherboards',18390,0,7,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1139,'ZPU-MOB-0139','ZENTRAVA Z790 V9','ZENTRAVA','Motherboards','Computer Components','Motherboards',16290,0,0,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1140,'ZPU-MOB-0140','ZENTRAVA Z890 V10','ZENTRAVA','Motherboards','Computer Components','Motherboards',21990,0,13,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1141,'ZPU-MOB-0141','ZYMBORA A320M Start','ZYMBORA','Motherboards','Computer Components','Motherboards',2890,0,1,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1142,'ZPU-MOB-0142','ZYMBORA A520M Plus','ZYMBORA','Motherboards','Computer Components','Motherboards',3990,0,24,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1143,'ZPU-MOB-0143','ZYMBORA B450M Plus','ZYMBORA','Motherboards','Computer Components','Motherboards',4590,0,22,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1144,'ZPU-MOB-0144','ZYMBORA B550M Plus','ZYMBORA','Motherboards','Computer Components','Motherboards',6190,0,9,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1145,'ZPU-MOB-0145','ZYMBORA B650M Plus','ZYMBORA','Motherboards','Computer Components','Motherboards',8390,0,3,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1146,'ZPU-MOB-0146','ZYMBORA B650X Gaming','ZYMBORA','Motherboards','Computer Components','Motherboards',11990,0,21,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1147,'ZPU-MOB-0147','ZYMBORA X570X Pro','ZYMBORA','Motherboards','Computer Components','Motherboards',13890,0,13,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1148,'ZPU-MOB-0148','ZYMBORA X670X Elite','ZYMBORA','Motherboards','Computer Components','Motherboards',17790,0,17,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1149,'ZPU-MOB-0149','ZYMBORA Z790X Pro','ZYMBORA','Motherboards','Computer Components','Motherboards',15790,0,6,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1150,'ZPU-MOB-0150','ZYMBORA Z890X Elite','ZYMBORA','Motherboards','Computer Components','Motherboards',21590,0,14,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1151,'ZPU-PSU-0151','ZUPTRON Power 450W','ZUPTRON','Power Supplies (PSU)','Computer Components','Power Supplies',1590,0,9,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1152,'ZPU-PSU-0152','ZUPTRON Power 500W','ZUPTRON','Power Supplies (PSU)','Computer Components','Power Supplies',1890,0,10,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1153,'ZPU-PSU-0153','ZUPTRON Power 550W','ZUPTRON','Power Supplies (PSU)','Computer Components','Power Supplies',2290,0,15,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1154,'ZPU-PSU-0154','ZUPTRON Power 600W','ZUPTRON','Power Supplies (PSU)','Computer Components','Power Supplies',2690,0,22,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1155,'ZPU-PSU-0155','ZUPTRON Power 650W','ZUPTRON','Power Supplies (PSU)','Computer Components','Power Supplies',3190,0,18,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1156,'ZPU-PSU-0156','ZUPTRON Power 700W','ZUPTRON','Power Supplies (PSU)','Computer Components','Power Supplies',3690,0,10,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1157,'ZPU-PSU-0157','ZUPTRON Power 750W','ZUPTRON','Power Supplies (PSU)','Computer Components','Power Supplies',4290,0,22,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1158,'ZPU-PSU-0158','ZUPTRON Power 850W','ZUPTRON','Power Supplies (PSU)','Computer Components','Power Supplies',5590,0,19,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1159,'ZPU-PSU-0159','ZUPTRON Power 1000W','ZUPTRON','Power Supplies (PSU)','Computer Components','Power Supplies',7790,0,13,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1160,'ZPU-PSU-0160','ZUPTRON Power 1200W','ZUPTRON','Power Supplies (PSU)','Computer Components','Power Supplies',10490,0,10,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1161,'ZPU-PSU-0161','ZEVCORE Volt 450W','ZEVCORE','Power Supplies (PSU)','Computer Components','Power Supplies',1690,0,6,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1162,'ZPU-PSU-0162','ZEVCORE Volt 500W','ZEVCORE','Power Supplies (PSU)','Computer Components','Power Supplies',1990,0,10,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1163,'ZPU-PSU-0163','ZEVCORE Volt 550W','ZEVCORE','Power Supplies (PSU)','Computer Components','Power Supplies',2390,0,24,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1164,'ZPU-PSU-0164','ZEVCORE Volt 600W','ZEVCORE','Power Supplies (PSU)','Computer Components','Power Supplies',2790,0,10,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1165,'ZPU-PSU-0165','ZEVCORE Volt 650W','ZEVCORE','Power Supplies (PSU)','Computer Components','Power Supplies',3390,0,0,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1166,'ZPU-PSU-0166','ZEVCORE Volt 700W','ZEVCORE','Power Supplies (PSU)','Computer Components','Power Supplies',3890,0,18,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1167,'ZPU-PSU-0167','ZEVCORE Volt 750W','ZEVCORE','Power Supplies (PSU)','Computer Components','Power Supplies',4490,0,11,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1168,'ZPU-PSU-0168','ZEVCORE Volt 850W','ZEVCORE','Power Supplies (PSU)','Computer Components','Power Supplies',5890,0,5,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1169,'ZPU-PSU-0169','ZEVCORE Volt 1000W','ZEVCORE','Power Supplies (PSU)','Computer Components','Power Supplies',8190,0,10,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1170,'ZPU-PSU-0170','ZEVCORE Volt 1200W','ZEVCORE','Power Supplies (PSU)','Computer Components','Power Supplies',10990,0,8,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1171,'ZPU-PSU-0171','ZOLTARA Energy 450W','ZOLTARA','Power Supplies (PSU)','Computer Components','Power Supplies',1490,0,26,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1172,'ZPU-PSU-0172','ZOLTARA Energy 500W','ZOLTARA','Power Supplies (PSU)','Computer Components','Power Supplies',1790,0,9,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1173,'ZPU-PSU-0173','ZOLTARA Energy 550W','ZOLTARA','Power Supplies (PSU)','Computer Components','Power Supplies',2190,0,2,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1174,'ZPU-PSU-0174','ZOLTARA Energy 600W','ZOLTARA','Power Supplies (PSU)','Computer Components','Power Supplies',2590,0,17,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1175,'ZPU-PSU-0175','ZOLTARA Energy 650W','ZOLTARA','Power Supplies (PSU)','Computer Components','Power Supplies',3090,0,8,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1176,'ZPU-PSU-0176','ZOLTARA Energy 700W','ZOLTARA','Power Supplies (PSU)','Computer Components','Power Supplies',3590,0,2,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1177,'ZPU-PSU-0177','ZOLTARA Energy 750W','ZOLTARA','Power Supplies (PSU)','Computer Components','Power Supplies',4090,0,13,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1178,'ZPU-PSU-0178','ZOLTARA Energy 850W','ZOLTARA','Power Supplies (PSU)','Computer Components','Power Supplies',5390,0,20,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1179,'ZPU-PSU-0179','ZOLTARA Energy 1000W','ZOLTARA','Power Supplies (PSU)','Computer Components','Power Supplies',7490,0,11,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1180,'ZPU-PSU-0180','ZOLTARA Energy 1200W','ZOLTARA','Power Supplies (PSU)','Computer Components','Power Supplies',10090,0,10,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1181,'ZPU-CAS-0181','ZAVENTRA Case C100','ZAVENTRA','Computer Cases','Computer Components','Cases',1790,0,18,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1182,'ZPU-CAS-0182','ZAVENTRA Case C200','ZAVENTRA','Computer Cases','Computer Components','Cases',2190,0,5,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1183,'ZPU-CAS-0183','ZAVENTRA Case C300','ZAVENTRA','Computer Cases','Computer Components','Cases',2690,0,19,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1184,'ZPU-CAS-0184','ZAVENTRA Case C400','ZAVENTRA','Computer Cases','Computer Components','Cases',3190,0,12,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1185,'ZPU-CAS-0185','ZAVENTRA Case C500','ZAVENTRA','Computer Cases','Computer Components','Cases',3590,0,1,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1186,'ZPU-CAS-0186','ZAVENTRA Case C600','ZAVENTRA','Computer Cases','Computer Components','Cases',3990,0,18,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1187,'ZPU-CAS-0187','ZAVENTRA Case C700','ZAVENTRA','Computer Cases','Computer Components','Cases',4490,0,13,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1188,'ZPU-CAS-0188','ZAVENTRA Case C800','ZAVENTRA','Computer Cases','Computer Components','Cases',4990,0,0,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1189,'ZPU-CAS-0189','ZAVENTRA Case C900','ZAVENTRA','Computer Cases','Computer Components','Cases',5390,0,1,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1190,'ZPU-CAS-0190','ZAVENTRA Case C1000','ZAVENTRA','Computer Cases','Computer Components','Cases',5790,0,7,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1191,'ZPU-CAS-0191','ZENTHRA Tower T100','ZENTHRA','Computer Cases','Computer Components','Cases',1890,0,10,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1192,'ZPU-CAS-0192','ZENTHRA Tower T200','ZENTHRA','Computer Cases','Computer Components','Cases',2390,0,3,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1193,'ZPU-CAS-0193','ZENTHRA Tower T300','ZENTHRA','Computer Cases','Computer Components','Cases',2790,0,10,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1194,'ZPU-CAS-0194','ZENTHRA Tower T400','ZENTHRA','Computer Cases','Computer Components','Cases',3290,0,20,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1195,'ZPU-CAS-0195','ZENTHRA Tower T500','ZENTHRA','Computer Cases','Computer Components','Cases',3790,0,11,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1196,'ZPU-CAS-0196','ZENTHRA Tower T600','ZENTHRA','Computer Cases','Computer Components','Cases',4290,0,12,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1197,'ZPU-CAS-0197','ZENTHRA Tower T700','ZENTHRA','Computer Cases','Computer Components','Cases',4690,0,14,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1198,'ZPU-CAS-0198','ZENTHRA Tower T800','ZENTHRA','Computer Cases','Computer Components','Cases',5190,0,1,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1199,'ZPU-CAS-0199','ZENTHRA Tower T900','ZENTHRA','Computer Cases','Computer Components','Cases',5690,0,9,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1200,'ZPU-CAS-0200','ZENTHRA Tower T1000','ZENTHRA','Computer Cases','Computer Components','Cases',6090,0,11,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1201,'ZPU-CAS-0201','ZYVORA Frame F100','ZYVORA','Computer Cases','Computer Components','Cases',1690,0,17,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1202,'ZPU-CAS-0202','ZYVORA Frame F200','ZYVORA','Computer Cases','Computer Components','Cases',2190,0,8,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1203,'ZPU-CAS-0203','ZYVORA Frame F300','ZYVORA','Computer Cases','Computer Components','Cases',2590,0,9,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1204,'ZPU-CAS-0204','ZYVORA Frame F400','ZYVORA','Computer Cases','Computer Components','Cases',2990,0,14,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1205,'ZPU-CAS-0205','ZYVORA Frame F500','ZYVORA','Computer Cases','Computer Components','Cases',3490,0,15,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1206,'ZPU-CAS-0206','ZYVORA Frame F600','ZYVORA','Computer Cases','Computer Components','Cases',3890,0,12,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1207,'ZPU-CAS-0207','ZYVORA Frame F700','ZYVORA','Computer Cases','Computer Components','Cases',4290,0,0,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1208,'ZPU-CAS-0208','ZYVORA Frame F800','ZYVORA','Computer Cases','Computer Components','Cases',4790,0,4,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1209,'ZPU-CAS-0209','ZYVORA Frame F900','ZYVORA','Computer Cases','Computer Components','Cases',5190,0,2,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1210,'ZPU-CAS-0210','ZYVORA Frame F1000','ZYVORA','Computer Cases','Computer Components','Cases',5590,0,6,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1211,'ZPU-COL-0211','ZYROVEX AirCool A120','ZYROVEX','Cooling Systems','Computer Components','CPU Coolers',900,0,7,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1212,'ZPU-COL-0212','ZYROVEX AirCool A140','ZYROVEX','Cooling Systems','Computer Components','CPU Coolers',1190,0,12,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1213,'ZPU-COL-0213','ZYROVEX AirCool A160','ZYROVEX','Cooling Systems','Computer Components','CPU Coolers',1490,0,17,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1214,'ZPU-COL-0214','ZYROVEX AirCool A180','ZYROVEX','Cooling Systems','Computer Components','CPU Coolers',1790,0,15,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1215,'ZPU-COL-0215','ZYROVEX AirCool A200','ZYROVEX','Cooling Systems','Computer Components','CPU Coolers',2190,0,19,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1216,'ZPU-COL-0216','ZYROVEX LiquidCool L120','ZYROVEX','Cooling Systems','Computer Components','CPU Coolers',3790,0,11,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1217,'ZPU-COL-0217','ZYROVEX LiquidCool L240','ZYROVEX','Cooling Systems','Computer Components','CPU Coolers',5190,0,8,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1218,'ZPU-COL-0218','ZYROVEX LiquidCool L280','ZYROVEX','Cooling Systems','Computer Components','CPU Coolers',5990,0,14,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1219,'ZPU-COL-0219','ZYROVEX LiquidCool L360','ZYROVEX','Cooling Systems','Computer Components','CPU Coolers',7790,0,6,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1220,'ZPU-COL-0220','ZYROVEX LiquidCool L420','ZYROVEX','Cooling Systems','Computer Components','CPU Coolers',9490,0,12,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1221,'ZPU-COL-0221','ZEPHYRIX Breeze B120','ZEPHYRIX','Cooling Systems','Computer Components','CPU Coolers',940,0,10,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1222,'ZPU-COL-0222','ZEPHYRIX Breeze B140','ZEPHYRIX','Cooling Systems','Computer Components','CPU Coolers',1290,0,14,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1223,'ZPU-COL-0223','ZEPHYRIX Breeze B160','ZEPHYRIX','Cooling Systems','Computer Components','CPU Coolers',1590,0,6,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1224,'ZPU-COL-0224','ZEPHYRIX Breeze B180','ZEPHYRIX','Cooling Systems','Computer Components','CPU Coolers',1890,0,27,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1225,'ZPU-COL-0225','ZEPHYRIX Breeze B200','ZEPHYRIX','Cooling Systems','Computer Components','CPU Coolers',2290,0,15,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1226,'ZPU-COL-0226','ZEPHYRIX LiquidFlow F120','ZEPHYRIX','Cooling Systems','Computer Components','CPU Coolers',3990,0,12,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1227,'ZPU-COL-0227','ZEPHYRIX LiquidFlow F240','ZEPHYRIX','Cooling Systems','Computer Components','CPU Coolers',5490,0,17,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1228,'ZPU-COL-0228','ZEPHYRIX LiquidFlow F280','ZEPHYRIX','Cooling Systems','Computer Components','CPU Coolers',6290,0,12,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1229,'ZPU-COL-0229','ZEPHYRIX LiquidFlow F360','ZEPHYRIX','Cooling Systems','Computer Components','CPU Coolers',8190,0,4,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1230,'ZPU-COL-0230','ZEPHYRIX LiquidFlow F420','ZEPHYRIX','Cooling Systems','Computer Components','CPU Coolers',9990,0,7,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1231,'ZPU-COL-0231','ZUVENTIX Frost V120','ZUVENTIX','Cooling Systems','Computer Components','CPU Coolers',860,0,25,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1232,'ZPU-COL-0232','ZUVENTIX Frost V140','ZUVENTIX','Cooling Systems','Computer Components','CPU Coolers',1190,0,20,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1233,'ZPU-COL-0233','ZUVENTIX Frost V160','ZUVENTIX','Cooling Systems','Computer Components','CPU Coolers',1390,0,16,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1234,'ZPU-COL-0234','ZUVENTIX Frost V180','ZUVENTIX','Cooling Systems','Computer Components','CPU Coolers',1690,0,6,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1235,'ZPU-COL-0235','ZUVENTIX Frost V200','ZUVENTIX','Cooling Systems','Computer Components','CPU Coolers',2090,0,11,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1236,'ZPU-COL-0236','ZUVENTIX Aqua A120','ZUVENTIX','Cooling Systems','Computer Components','CPU Coolers',3590,0,10,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1237,'ZPU-COL-0237','ZUVENTIX Aqua A240','ZUVENTIX','Cooling Systems','Computer Components','CPU Coolers',4990,0,22,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1238,'ZPU-COL-0238','ZUVENTIX Aqua A280','ZUVENTIX','Cooling Systems','Computer Components','CPU Coolers',5790,0,0,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1239,'ZPU-COL-0239','ZUVENTIX Aqua A360','ZUVENTIX','Cooling Systems','Computer Components','CPU Coolers',7490,0,17,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1240,'ZPU-COL-0240','ZUVENTIX Aqua A420','ZUVENTIX','Cooling Systems','Computer Components','CPU Coolers',9090,0,10,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1241,'ZPU-KEY-0241','ZEPQORA Key K100','ZEPQORA','Keyboards','Peripherals and Accessories','Keyboards',350,0,0,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1242,'ZPU-KEY-0242','ZEPQORA Key K200','ZEPQORA','Keyboards','Peripherals and Accessories','Keyboards',500,0,29,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1243,'ZPU-KEY-0243','ZEPQORA Key K300','ZEPQORA','Keyboards','Peripherals and Accessories','Keyboards',650,0,49,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1244,'ZPU-KEY-0244','ZEPQORA Key K400','ZEPQORA','Keyboards','Peripherals and Accessories','Keyboards',800,0,37,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1245,'ZPU-KEY-0245','ZEPQORA Key K500','ZEPQORA','Keyboards','Peripherals and Accessories','Keyboards',950,0,0,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1246,'ZPU-KEY-0246','ZEPQORA Mechanical M100','ZEPQORA','Keyboards','Peripherals and Accessories','Keyboards',1790,0,2,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1247,'ZPU-KEY-0247','ZEPQORA Mechanical M200','ZEPQORA','Keyboards','Peripherals and Accessories','Keyboards',2290,0,38,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1248,'ZPU-KEY-0248','ZEPQORA Mechanical M300','ZEPQORA','Keyboards','Peripherals and Accessories','Keyboards',2790,0,28,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1249,'ZPU-KEY-0249','ZEPQORA Mechanical M400','ZEPQORA','Keyboards','Peripherals and Accessories','Keyboards',3290,0,25,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1250,'ZPU-KEY-0250','ZEPQORA Mechanical M500','ZEPQORA','Keyboards','Peripherals and Accessories','Keyboards',3790,0,23,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1251,'ZPU-KEY-0251','ZUPULSE Type T100','ZUPULSE','Keyboards','Peripherals and Accessories','Keyboards',370,0,36,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1252,'ZPU-KEY-0252','ZUPULSE Type T200','ZUPULSE','Keyboards','Peripherals and Accessories','Keyboards',520,0,30,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1253,'ZPU-KEY-0253','ZUPULSE Type T300','ZUPULSE','Keyboards','Peripherals and Accessories','Keyboards',680,0,11,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1254,'ZPU-KEY-0254','ZUPULSE Type T400','ZUPULSE','Keyboards','Peripherals and Accessories','Keyboards',840,0,34,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1255,'ZPU-KEY-0255','ZUPULSE Type T500','ZUPULSE','Keyboards','Peripherals and Accessories','Keyboards',1000,0,3,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1256,'ZPU-KEY-0256','ZUPULSE Mechanical MX100','ZUPULSE','Keyboards','Peripherals and Accessories','Keyboards',1890,0,0,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1257,'ZPU-KEY-0257','ZUPULSE Mechanical MX200','ZUPULSE','Keyboards','Peripherals and Accessories','Keyboards',2390,0,33,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1258,'ZPU-KEY-0258','ZUPULSE Mechanical MX300','ZUPULSE','Keyboards','Peripherals and Accessories','Keyboards',2890,0,16,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1259,'ZPU-KEY-0259','ZUPULSE Mechanical MX400','ZUPULSE','Keyboards','Peripherals and Accessories','Keyboards',3490,0,13,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1260,'ZPU-KEY-0260','ZUPULSE Mechanical MX500','ZUPULSE','Keyboards','Peripherals and Accessories','Keyboards',3990,0,22,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1261,'ZPU-KEY-0261','ZYNTRIX Board B100','ZYNTRIX','Keyboards','Peripherals and Accessories','Keyboards',340,0,34,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1262,'ZPU-KEY-0262','ZYNTRIX Board B200','ZYNTRIX','Keyboards','Peripherals and Accessories','Keyboards',480,0,35,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1263,'ZPU-KEY-0263','ZYNTRIX Board B300','ZYNTRIX','Keyboards','Peripherals and Accessories','Keyboards',620,0,46,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1264,'ZPU-KEY-0264','ZYNTRIX Board B400','ZYNTRIX','Keyboards','Peripherals and Accessories','Keyboards',770,0,28,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1265,'ZPU-KEY-0265','ZYNTRIX Board B500','ZYNTRIX','Keyboards','Peripherals and Accessories','Keyboards',910,0,1,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1266,'ZPU-KEY-0266','ZYNTRIX Mechanical BX100','ZYNTRIX','Keyboards','Peripherals and Accessories','Keyboards',1690,0,39,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1267,'ZPU-KEY-0267','ZYNTRIX Mechanical BX200','ZYNTRIX','Keyboards','Peripherals and Accessories','Keyboards',2190,0,36,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1268,'ZPU-KEY-0268','ZYNTRIX Mechanical BX300','ZYNTRIX','Keyboards','Peripherals and Accessories','Keyboards',2690,0,25,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1269,'ZPU-KEY-0269','ZYNTRIX Mechanical BX400','ZYNTRIX','Keyboards','Peripherals and Accessories','Keyboards',3190,0,16,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1270,'ZPU-KEY-0270','ZYNTRIX Mechanical BX500','ZYNTRIX','Keyboards','Peripherals and Accessories','Keyboards',3590,0,21,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1271,'ZPU-MSE-0271','ZUMETRIX Click C100','ZUMETRIX','Gaming Mice','Peripherals and Accessories','Mice',400,0,18,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1272,'ZPU-MSE-0272','ZUMETRIX Click C200','ZUMETRIX','Gaming Mice','Peripherals and Accessories','Mice',650,0,48,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1273,'ZPU-MSE-0273','ZUMETRIX Click C300','ZUMETRIX','Gaming Mice','Peripherals and Accessories','Mice',900,0,11,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1274,'ZPU-MSE-0274','ZUMETRIX Click C400','ZUMETRIX','Gaming Mice','Peripherals and Accessories','Mice',1190,0,34,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1275,'ZPU-MSE-0275','ZUMETRIX Click C500','ZUMETRIX','Gaming Mice','Peripherals and Accessories','Mice',1390,0,46,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1276,'ZPU-MSE-0276','ZUMETRIX Pro P100','ZUMETRIX','Gaming Mice','Peripherals and Accessories','Mice',1490,0,29,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1277,'ZPU-MSE-0277','ZUMETRIX Pro P200','ZUMETRIX','Gaming Mice','Peripherals and Accessories','Mice',2090,0,33,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1278,'ZPU-MSE-0278','ZUMETRIX Pro P300','ZUMETRIX','Gaming Mice','Peripherals and Accessories','Mice',2690,0,33,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1279,'ZPU-MSE-0279','ZUMETRIX Pro P400','ZUMETRIX','Gaming Mice','Peripherals and Accessories','Mice',3290,0,27,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1280,'ZPU-MSE-0280','ZUMETRIX Pro P500','ZUMETRIX','Gaming Mice','Peripherals and Accessories','Mice',3890,0,23,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1281,'ZPU-MSE-0281','ZYQORA Glide G100','ZYQORA','Gaming Mice','Peripherals and Accessories','Mice',420,0,31,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1282,'ZPU-MSE-0282','ZYQORA Glide G200','ZYQORA','Gaming Mice','Peripherals and Accessories','Mice',680,0,1,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1283,'ZPU-MSE-0283','ZYQORA Glide G300','ZYQORA','Gaming Mice','Peripherals and Accessories','Mice',940,0,18,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1284,'ZPU-MSE-0284','ZYQORA Glide G400','ZYQORA','Gaming Mice','Peripherals and Accessories','Mice',1190,0,11,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1285,'ZPU-MSE-0285','ZYQORA Glide G500','ZYQORA','Gaming Mice','Peripherals and Accessories','Mice',1490,0,44,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1286,'ZPU-MSE-0286','ZYQORA Precision P100','ZYQORA','Gaming Mice','Peripherals and Accessories','Mice',1590,0,16,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1287,'ZPU-MSE-0287','ZYQORA Precision P200','ZYQORA','Gaming Mice','Peripherals and Accessories','Mice',2190,0,35,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1288,'ZPU-MSE-0288','ZYQORA Precision P300','ZYQORA','Gaming Mice','Peripherals and Accessories','Mice',2790,0,29,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1289,'ZPU-MSE-0289','ZYQORA Precision P400','ZYQORA','Gaming Mice','Peripherals and Accessories','Mice',3490,0,23,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1290,'ZPU-MSE-0290','ZYQORA Precision P500','ZYQORA','Gaming Mice','Peripherals and Accessories','Mice',4090,0,18,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1291,'ZPU-MSE-0291','ZEVNIX Swift S100','ZEVNIX','Gaming Mice','Peripherals and Accessories','Mice',380,0,37,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1292,'ZPU-MSE-0292','ZEVNIX Swift S200','ZEVNIX','Gaming Mice','Peripherals and Accessories','Mice',620,0,46,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1293,'ZPU-MSE-0293','ZEVNIX Swift S300','ZEVNIX','Gaming Mice','Peripherals and Accessories','Mice',860,0,11,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1294,'ZPU-MSE-0294','ZEVNIX Swift S400','ZEVNIX','Gaming Mice','Peripherals and Accessories','Mice',1090,0,37,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1295,'ZPU-MSE-0295','ZEVNIX Swift S500','ZEVNIX','Gaming Mice','Peripherals and Accessories','Mice',1290,0,3,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1296,'ZPU-MSE-0296','ZEVNIX Pro X100','ZEVNIX','Gaming Mice','Peripherals and Accessories','Mice',1390,0,27,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1297,'ZPU-MSE-0297','ZEVNIX Pro X200','ZEVNIX','Gaming Mice','Peripherals and Accessories','Mice',1990,0,16,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1298,'ZPU-MSE-0298','ZEVNIX Pro X300','ZEVNIX','Gaming Mice','Peripherals and Accessories','Mice',2590,0,22,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1299,'ZPU-MSE-0299','ZEVNIX Pro X400','ZEVNIX','Gaming Mice','Peripherals and Accessories','Mice',3190,0,3,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1300,'ZPU-MSE-0300','ZEVNIX Pro X500','ZEVNIX','Gaming Mice','Peripherals and Accessories','Mice',3690,0,0,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1301,'ZPU-HDS-0301','ZYNOVAIR Sound S100','ZYNOVAIR','Headsets','Peripherals and Accessories','Headsets',700,0,54,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1302,'ZPU-HDS-0302','ZYNOVAIR Sound S200','ZYNOVAIR','Headsets','Peripherals and Accessories','Headsets',1090,0,20,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1303,'ZPU-HDS-0303','ZYNOVAIR Sound S300','ZYNOVAIR','Headsets','Peripherals and Accessories','Headsets',1490,0,25,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1304,'ZPU-HDS-0304','ZYNOVAIR Sound S400','ZYNOVAIR','Headsets','Peripherals and Accessories','Headsets',1890,0,27,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1305,'ZPU-HDS-0305','ZYNOVAIR Sound S500','ZYNOVAIR','Headsets','Peripherals and Accessories','Headsets',2290,0,25,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1306,'ZPU-HDS-0306','ZYNOVAIR Gaming G100','ZYNOVAIR','Headsets','Peripherals and Accessories','Headsets',2490,0,15,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1307,'ZPU-HDS-0307','ZYNOVAIR Gaming G200','ZYNOVAIR','Headsets','Peripherals and Accessories','Headsets',3190,0,38,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1308,'ZPU-HDS-0308','ZYNOVAIR Gaming G300','ZYNOVAIR','Headsets','Peripherals and Accessories','Headsets',3890,0,3,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1309,'ZPU-HDS-0309','ZYNOVAIR Gaming G400','ZYNOVAIR','Headsets','Peripherals and Accessories','Headsets',4590,0,31,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1310,'ZPU-HDS-0310','ZYNOVAIR Gaming G500','ZYNOVAIR','Headsets','Peripherals and Accessories','Headsets',5290,0,18,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1311,'ZPU-HDS-0311','ZUPHONIX Audio A100','ZUPHONIX','Headsets','Peripherals and Accessories','Headsets',740,0,26,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1312,'ZPU-HDS-0312','ZUPHONIX Audio A200','ZUPHONIX','Headsets','Peripherals and Accessories','Headsets',1190,0,22,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1313,'ZPU-HDS-0313','ZUPHONIX Audio A300','ZUPHONIX','Headsets','Peripherals and Accessories','Headsets',1590,0,17,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1314,'ZPU-HDS-0314','ZUPHONIX Audio A400','ZUPHONIX','Headsets','Peripherals and Accessories','Headsets',1990,0,44,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1315,'ZPU-HDS-0315','ZUPHONIX Audio A500','ZUPHONIX','Headsets','Peripherals and Accessories','Headsets',2390,0,19,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1316,'ZPU-HDS-0316','ZUPHONIX Gaming GX100','ZUPHONIX','Headsets','Peripherals and Accessories','Headsets',2590,0,4,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1317,'ZPU-HDS-0317','ZUPHONIX Gaming GX200','ZUPHONIX','Headsets','Peripherals and Accessories','Headsets',3390,0,34,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1318,'ZPU-HDS-0318','ZUPHONIX Gaming GX300','ZUPHONIX','Headsets','Peripherals and Accessories','Headsets',4090,0,17,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1319,'ZPU-HDS-0319','ZUPHONIX Gaming GX400','ZUPHONIX','Headsets','Peripherals and Accessories','Headsets',4790,0,30,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1320,'ZPU-HDS-0320','ZUPHONIX Gaming GX500','ZUPHONIX','Headsets','Peripherals and Accessories','Headsets',5590,0,18,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1321,'ZPU-HDS-0321','ZENTRIXA Pulse P100','ZENTRIXA','Headsets','Peripherals and Accessories','Headsets',670,0,4,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1322,'ZPU-HDS-0322','ZENTRIXA Pulse P200','ZENTRIXA','Headsets','Peripherals and Accessories','Headsets',1090,0,30,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1323,'ZPU-HDS-0323','ZENTRIXA Pulse P300','ZENTRIXA','Headsets','Peripherals and Accessories','Headsets',1390,0,0,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1324,'ZPU-HDS-0324','ZENTRIXA Pulse P400','ZENTRIXA','Headsets','Peripherals and Accessories','Headsets',1790,0,1,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1325,'ZPU-HDS-0325','ZENTRIXA Pulse P500','ZENTRIXA','Headsets','Peripherals and Accessories','Headsets',2190,0,43,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1326,'ZPU-HDS-0326','ZENTRIXA Surround X100','ZENTRIXA','Headsets','Peripherals and Accessories','Headsets',2390,0,26,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1327,'ZPU-HDS-0327','ZENTRIXA Surround X200','ZENTRIXA','Headsets','Peripherals and Accessories','Headsets',3090,0,17,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1328,'ZPU-HDS-0328','ZENTRIXA Surround X300','ZENTRIXA','Headsets','Peripherals and Accessories','Headsets',3690,0,0,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1329,'ZPU-HDS-0329','ZENTRIXA Surround X400','ZENTRIXA','Headsets','Peripherals and Accessories','Headsets',4390,0,5,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1330,'ZPU-HDS-0330','ZENTRIXA Surround X500','ZENTRIXA','Headsets','Peripherals and Accessories','Headsets',5090,0,27,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1331,'ZPU-PAD-0331','ZEPQORA Mat M100','ZEPQORA','Mousepads','Peripherals and Accessories','Mouse Pads',150,0,3,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1332,'ZPU-PAD-0332','ZEPQORA Mat M200','ZEPQORA','Mousepads','Peripherals and Accessories','Mouse Pads',230,0,33,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1333,'ZPU-PAD-0333','ZEPQORA Mat M300','ZEPQORA','Mousepads','Peripherals and Accessories','Mouse Pads',310,0,22,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1334,'ZPU-PAD-0334','ZEPQORA Mat M400','ZEPQORA','Mousepads','Peripherals and Accessories','Mouse Pads',390,0,30,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1335,'ZPU-PAD-0335','ZEPQORA Mat M500','ZEPQORA','Mousepads','Peripherals and Accessories','Mouse Pads',470,0,15,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1336,'ZPU-PAD-0336','ZEPQORA Extended E100','ZEPQORA','Mousepads','Peripherals and Accessories','Mouse Pads',500,0,19,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1337,'ZPU-PAD-0337','ZEPQORA Extended E200','ZEPQORA','Mousepads','Peripherals and Accessories','Mouse Pads',700,0,24,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1338,'ZPU-PAD-0338','ZEPQORA Extended E300','ZEPQORA','Mousepads','Peripherals and Accessories','Mouse Pads',900,0,35,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1339,'ZPU-PAD-0339','ZEPQORA Extended E400','ZEPQORA','Mousepads','Peripherals and Accessories','Mouse Pads',1090,0,17,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1340,'ZPU-PAD-0340','ZEPQORA Extended E500','ZEPQORA','Mousepads','Peripherals and Accessories','Mouse Pads',1290,0,1,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1341,'ZPU-PAD-0341','ZUMATRA Surface S100','ZUMATRA','Mousepads','Peripherals and Accessories','Mouse Pads',160,0,26,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1342,'ZPU-PAD-0342','ZUMATRA Surface S200','ZUMATRA','Mousepads','Peripherals and Accessories','Mouse Pads',240,0,24,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1343,'ZPU-PAD-0343','ZUMATRA Surface S300','ZUMATRA','Mousepads','Peripherals and Accessories','Mouse Pads',330,0,45,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1344,'ZPU-PAD-0344','ZUMATRA Surface S400','ZUMATRA','Mousepads','Peripherals and Accessories','Mouse Pads',410,0,0,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1345,'ZPU-PAD-0345','ZUMATRA Surface S500','ZUMATRA','Mousepads','Peripherals and Accessories','Mouse Pads',490,0,24,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1346,'ZPU-PAD-0346','ZUMATRA Extended X100','ZUMATRA','Mousepads','Peripherals and Accessories','Mouse Pads',520,0,1,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1347,'ZPU-PAD-0347','ZUMATRA Extended X200','ZUMATRA','Mousepads','Peripherals and Accessories','Mouse Pads',740,0,22,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1348,'ZPU-PAD-0348','ZUMATRA Extended X300','ZUMATRA','Mousepads','Peripherals and Accessories','Mouse Pads',940,0,33,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1349,'ZPU-PAD-0349','ZUMATRA Extended X400','ZUMATRA','Mousepads','Peripherals and Accessories','Mouse Pads',1190,0,16,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1350,'ZPU-PAD-0350','ZUMATRA Extended X500','ZUMATRA','Mousepads','Peripherals and Accessories','Mouse Pads',1390,0,0,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1351,'ZPU-PAD-0351','ZYGLIDE Glide G100','ZYGLIDE','Mousepads','Peripherals and Accessories','Mouse Pads',140,0,52,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1352,'ZPU-PAD-0352','ZYGLIDE Glide G200','ZYGLIDE','Mousepads','Peripherals and Accessories','Mouse Pads',220,0,37,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1353,'ZPU-PAD-0353','ZYGLIDE Glide G300','ZYGLIDE','Mousepads','Peripherals and Accessories','Mouse Pads',300,0,41,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1354,'ZPU-PAD-0354','ZYGLIDE Glide G400','ZYGLIDE','Mousepads','Peripherals and Accessories','Mouse Pads',370,0,31,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1355,'ZPU-PAD-0355','ZYGLIDE Glide G500','ZYGLIDE','Mousepads','Peripherals and Accessories','Mouse Pads',450,0,36,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1356,'ZPU-PAD-0356','ZYGLIDE Control C100','ZYGLIDE','Mousepads','Peripherals and Accessories','Mouse Pads',480,0,1,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1357,'ZPU-PAD-0357','ZYGLIDE Control C200','ZYGLIDE','Mousepads','Peripherals and Accessories','Mouse Pads',670,0,11,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1358,'ZPU-PAD-0358','ZYGLIDE Control C300','ZYGLIDE','Mousepads','Peripherals and Accessories','Mouse Pads',860,0,29,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1359,'ZPU-PAD-0359','ZYGLIDE Control C400','ZYGLIDE','Mousepads','Peripherals and Accessories','Mouse Pads',1090,0,32,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1360,'ZPU-PAD-0360','ZYGLIDE Control C500','ZYGLIDE','Mousepads','Peripherals and Accessories','Mouse Pads',1190,0,16,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1361,'ZPU-CAM-0361','ZUQENTRA View V100','ZUQENTRA','Webcams','Peripherals and Accessories','Webcams',900,0,49,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1362,'ZPU-CAM-0362','ZUQENTRA View V200','ZUQENTRA','Webcams','Peripherals and Accessories','Webcams',1390,0,47,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1363,'ZPU-CAM-0363','ZUQENTRA View V300','ZUQENTRA','Webcams','Peripherals and Accessories','Webcams',1790,0,28,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1364,'ZPU-CAM-0364','ZUQENTRA View V400','ZUQENTRA','Webcams','Peripherals and Accessories','Webcams',2190,0,49,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1365,'ZPU-CAM-0365','ZUQENTRA View V500','ZUQENTRA','Webcams','Peripherals and Accessories','Webcams',2690,0,24,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1366,'ZPU-CAM-0366','ZUQENTRA Focus F100','ZUQENTRA','Webcams','Peripherals and Accessories','Webcams',2790,0,26,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1367,'ZPU-CAM-0367','ZUQENTRA Focus F200','ZUQENTRA','Webcams','Peripherals and Accessories','Webcams',3690,0,1,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1368,'ZPU-CAM-0368','ZUQENTRA Focus F300','ZUQENTRA','Webcams','Peripherals and Accessories','Webcams',4590,0,15,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1369,'ZPU-CAM-0369','ZUQENTRA Focus F400','ZUQENTRA','Webcams','Peripherals and Accessories','Webcams',5490,0,0,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1370,'ZPU-CAM-0370','ZUQENTRA Focus F500','ZUQENTRA','Webcams','Peripherals and Accessories','Webcams',6390,0,20,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1371,'ZPU-CAM-0371','ZENVORA Cam C100','ZENVORA','Webcams','Peripherals and Accessories','Webcams',940,0,18,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1372,'ZPU-CAM-0372','ZENVORA Cam C200','ZENVORA','Webcams','Peripherals and Accessories','Webcams',1390,0,15,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1373,'ZPU-CAM-0373','ZENVORA Cam C300','ZENVORA','Webcams','Peripherals and Accessories','Webcams',1890,0,48,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1374,'ZPU-CAM-0374','ZENVORA Cam C400','ZENVORA','Webcams','Peripherals and Accessories','Webcams',2390,0,2,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1375,'ZPU-CAM-0375','ZENVORA Cam C500','ZENVORA','Webcams','Peripherals and Accessories','Webcams',2790,0,27,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1376,'ZPU-CAM-0376','ZENVORA Stream S100','ZENVORA','Webcams','Peripherals and Accessories','Webcams',2890,0,16,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1377,'ZPU-CAM-0377','ZENVORA Stream S200','ZENVORA','Webcams','Peripherals and Accessories','Webcams',3890,0,4,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1378,'ZPU-CAM-0378','ZENVORA Stream S300','ZENVORA','Webcams','Peripherals and Accessories','Webcams',4790,0,23,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1379,'ZPU-CAM-0379','ZENVORA Stream S400','ZENVORA','Webcams','Peripherals and Accessories','Webcams',5790,0,0,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1380,'ZPU-CAM-0380','ZENVORA Stream S500','ZENVORA','Webcams','Peripherals and Accessories','Webcams',6690,0,27,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1381,'ZPU-CAM-0381','ZUPIXEL Vision V100','ZUPIXEL','Webcams','Peripherals and Accessories','Webcams',860,0,16,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1382,'ZPU-CAM-0382','ZUPIXEL Vision V200','ZUPIXEL','Webcams','Peripherals and Accessories','Webcams',1290,0,50,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1383,'ZPU-CAM-0383','ZUPIXEL Vision V300','ZUPIXEL','Webcams','Peripherals and Accessories','Webcams',1690,0,19,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1384,'ZPU-CAM-0384','ZUPIXEL Vision V400','ZUPIXEL','Webcams','Peripherals and Accessories','Webcams',2190,0,0,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1385,'ZPU-CAM-0385','ZUPIXEL Vision V500','ZUPIXEL','Webcams','Peripherals and Accessories','Webcams',2590,0,47,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1386,'ZPU-CAM-0386','ZUPIXEL Stream X100','ZUPIXEL','Webcams','Peripherals and Accessories','Webcams',2690,0,0,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1387,'ZPU-CAM-0387','ZUPIXEL Stream X200','ZUPIXEL','Webcams','Peripherals and Accessories','Webcams',3590,0,22,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1388,'ZPU-CAM-0388','ZUPIXEL Stream X300','ZUPIXEL','Webcams','Peripherals and Accessories','Webcams',4390,0,18,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1389,'ZPU-CAM-0389','ZUPIXEL Stream X400','ZUPIXEL','Webcams','Peripherals and Accessories','Webcams',5290,0,23,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1390,'ZPU-CAM-0390','ZUPIXEL Stream X500','ZUPIXEL','Webcams','Peripherals and Accessories','Webcams',6090,0,22,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1391,'ZPU-CBL-0391','ZUPHIXA USB-C Cable 1M','ZUPHIXA','Cables','Peripherals and Accessories','Cables',250,0,1,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1392,'ZPU-CBL-0392','ZUPHIXA USB-C Cable 2M','ZUPHIXA','Cables','Peripherals and Accessories','Cables',380,0,21,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1393,'ZPU-CBL-0393','ZUPHIXA USB-A Cable 1M','ZUPHIXA','Cables','Peripherals and Accessories','Cables',150,0,48,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1394,'ZPU-CBL-0394','ZUPHIXA USB-A Cable 2M','ZUPHIXA','Cables','Peripherals and Accessories','Cables',250,0,0,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1395,'ZPU-CBL-0395','ZUPHIXA HDMI Cable 1M','ZUPHIXA','Cables','Peripherals and Accessories','Cables',280,0,24,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1396,'ZPU-CBL-0396','ZUPHIXA HDMI Cable 2M','ZUPHIXA','Cables','Peripherals and Accessories','Cables',420,0,0,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1397,'ZPU-CBL-0397','ZUPHIXA DisplayPort Cable 1M','ZUPHIXA','Cables','Peripherals and Accessories','Cables',380,0,17,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1398,'ZPU-CBL-0398','ZUPHIXA DisplayPort Cable 2M','ZUPHIXA','Cables','Peripherals and Accessories','Cables',560,0,25,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1399,'ZPU-CBL-0399','ZUPHIXA SATA Cable 1M','ZUPHIXA','Cables','Peripherals and Accessories','Cables',120,0,5,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1400,'ZPU-CBL-0400','ZUPHIXA Ethernet Cable 5M','ZUPHIXA','Cables','Peripherals and Accessories','Cables',260,0,3,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1401,'ZPU-CBL-0401','ZULINKA USB-C Link 1M','ZULINKA','Cables','Peripherals and Accessories','Cables',260,0,18,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1402,'ZPU-CBL-0402','ZULINKA USB-C Link 2M','ZULINKA','Cables','Peripherals and Accessories','Cables',400,0,18,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1403,'ZPU-CBL-0403','ZULINKA USB-A Link 1M','ZULINKA','Cables','Peripherals and Accessories','Cables',160,0,46,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1404,'ZPU-CBL-0404','ZULINKA USB-A Link 2M','ZULINKA','Cables','Peripherals and Accessories','Cables',260,0,4,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1405,'ZPU-CBL-0405','ZULINKA HDMI Link 1M','ZULINKA','Cables','Peripherals and Accessories','Cables',290,0,42,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1406,'ZPU-CBL-0406','ZULINKA HDMI Link 2M','ZULINKA','Cables','Peripherals and Accessories','Cables',440,0,12,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1407,'ZPU-CBL-0407','ZULINKA Display Link 1M','ZULINKA','Cables','Peripherals and Accessories','Cables',400,0,24,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1408,'ZPU-CBL-0408','ZULINKA Display Link 2M','ZULINKA','Cables','Peripherals and Accessories','Cables',590,0,21,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1409,'ZPU-CBL-0409','ZULINKA SATA Link 1M','ZULINKA','Cables','Peripherals and Accessories','Cables',130,0,39,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1410,'ZPU-CBL-0410','ZULINKA Ethernet Link 5M','ZULINKA','Cables','Peripherals and Accessories','Cables',270,0,15,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1411,'ZPU-CBL-0411','ZENTRAC USB-C Flex 1M','ZENTRAC','Cables','Peripherals and Accessories','Cables',240,0,23,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1412,'ZPU-CBL-0412','ZENTRAC USB-C Flex 2M','ZENTRAC','Cables','Peripherals and Accessories','Cables',360,0,18,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1413,'ZPU-CBL-0413','ZENTRAC USB-A Flex 1M','ZENTRAC','Cables','Peripherals and Accessories','Cables',140,0,51,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1414,'ZPU-CBL-0414','ZENTRAC USB-A Flex 2M','ZENTRAC','Cables','Peripherals and Accessories','Cables',240,0,0,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1415,'ZPU-CBL-0415','ZENTRAC HDMI Flex 1M','ZENTRAC','Cables','Peripherals and Accessories','Cables',270,0,14,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1416,'ZPU-CBL-0416','ZENTRAC HDMI Flex 2M','ZENTRAC','Cables','Peripherals and Accessories','Cables',400,0,19,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1417,'ZPU-CBL-0417','ZENTRAC Display Flex 1M','ZENTRAC','Cables','Peripherals and Accessories','Cables',360,0,40,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1418,'ZPU-CBL-0418','ZENTRAC Display Flex 2M','ZENTRAC','Cables','Peripherals and Accessories','Cables',540,0,0,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1419,'ZPU-CBL-0419','ZENTRAC SATA Flex 1M','ZENTRAC','Cables','Peripherals and Accessories','Cables',120,0,0,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1420,'ZPU-CBL-0420','ZENTRAC Ethernet Flex 5M','ZENTRAC','Cables','Peripherals and Accessories','Cables',250,0,33,(extract(epoch from now())*1000)::bigint,'["#ede4fd","#6d28d9"]'::jsonb),
(1421,'ZPU-ADP-0421','ZUPHIXA USB-C to HDMI Adapter','ZUPHIXA','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',750,0,2,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1422,'ZPU-ADP-0422','ZUPHIXA USB-C to USB-A Adapter','ZUPHIXA','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',280,0,45,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1423,'ZPU-ADP-0423','ZUPHIXA USB-A to Ethernet Adapter','ZUPHIXA','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',550,0,2,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1424,'ZPU-ADP-0424','ZUPHIXA HDMI to VGA Adapter','ZUPHIXA','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',650,0,36,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1425,'ZPU-ADP-0425','ZUPHIXA DisplayPort to HDMI Adapter','ZUPHIXA','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',650,0,5,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1426,'ZPU-ADP-0426','ZUPHIXA USB-C 4-Port Hub','ZUPHIXA','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',550,0,33,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1427,'ZPU-ADP-0427','ZUPHIXA USB-A 4-Port Hub','ZUPHIXA','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',550,0,45,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1428,'ZPU-ADP-0428','ZUPHIXA USB-C 6-Port Hub','ZUPHIXA','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',850,0,38,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1429,'ZPU-ADP-0429','ZUPHIXA USB-C Multiport Hub','ZUPHIXA','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',1790,0,27,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1430,'ZPU-ADP-0430','ZUPHIXA SATA to USB Adapter','ZUPHIXA','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',700,0,45,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1431,'ZPU-ADP-0431','ZUCONNECT USB-C HDMI Adapter','ZUCONNECT','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',790,0,12,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1432,'ZPU-ADP-0432','ZUCONNECT USB-C USB Adapter','ZUCONNECT','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',290,0,37,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1433,'ZPU-ADP-0433','ZUCONNECT USB Ethernet Adapter','ZUCONNECT','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',580,0,35,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1434,'ZPU-ADP-0434','ZUCONNECT HDMI VGA Converter','ZUCONNECT','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',680,0,12,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1435,'ZPU-ADP-0435','ZUCONNECT DisplayPort HDMI Converter','ZUCONNECT','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',680,0,27,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1436,'ZPU-ADP-0436','ZUCONNECT 4-Port USB Hub','ZUCONNECT','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',580,0,48,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1437,'ZPU-ADP-0437','ZUCONNECT 5-Port USB Hub','ZUCONNECT','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',740,0,27,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1438,'ZPU-ADP-0438','ZUCONNECT 6-Port USB Hub','ZUCONNECT','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',890,0,41,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1439,'ZPU-ADP-0439','ZUCONNECT 8-Port USB Hub','ZUCONNECT','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',1190,0,18,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1440,'ZPU-ADP-0440','ZUCONNECT SATA USB Converter','ZUCONNECT','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',740,0,21,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1441,'ZPU-ADP-0441','ZYBRIDGE Type-C HDMI Bridge','ZYBRIDGE','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',720,0,19,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1442,'ZPU-ADP-0442','ZYBRIDGE Type-C USB Bridge','ZYBRIDGE','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',270,0,54,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1443,'ZPU-ADP-0443','ZYBRIDGE Ethernet Bridge Adapter','ZYBRIDGE','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',530,0,35,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1444,'ZPU-ADP-0444','ZYBRIDGE VGA HDMI Bridge','ZYBRIDGE','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',620,0,31,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1445,'ZPU-ADP-0445','ZYBRIDGE Display HDMI Bridge','ZYBRIDGE','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',620,0,34,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1446,'ZPU-ADP-0446','ZYBRIDGE USB Bridge 4-Port','ZYBRIDGE','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',530,0,26,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1447,'ZPU-ADP-0447','ZYBRIDGE USB Bridge 5-Port','ZYBRIDGE','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',670,0,34,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1448,'ZPU-ADP-0448','ZYBRIDGE USB Bridge 6-Port','ZYBRIDGE','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',820,0,35,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1449,'ZPU-ADP-0449','ZYBRIDGE USB Bridge 8-Port','ZYBRIDGE','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',1090,0,27,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1450,'ZPU-ADP-0450','ZYBRIDGE SATA Bridge Adapter','ZYBRIDGE','Adapters and Hubs','Peripherals and Accessories','Adapters and Hubs',670,0,45,(extract(epoch from now())*1000)::bigint,'["#dcf5e6","#0a7d4f"]'::jsonb),
(1451,'ZPU-MON-0451','ZUQENTRA View 19 HD','ZUQENTRA','Monitors','Peripherals and Accessories','Monitors',3190,0,12,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1452,'ZPU-MON-0452','ZUQENTRA View 20 HD','ZUQENTRA','Monitors','Peripherals and Accessories','Monitors',3490,0,12,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1453,'ZPU-MON-0453','ZUQENTRA View 21 FHD','ZUQENTRA','Monitors','Peripherals and Accessories','Monitors',4190,0,3,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1454,'ZPU-MON-0454','ZUQENTRA View 22 FHD','ZUQENTRA','Monitors','Peripherals and Accessories','Monitors',4590,0,0,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1455,'ZPU-MON-0455','ZUQENTRA View 23 FHD','ZUQENTRA','Monitors','Peripherals and Accessories','Monitors',4990,0,0,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1456,'ZPU-MON-0456','ZUQENTRA View 24 FHD','ZUQENTRA','Monitors','Peripherals and Accessories','Monitors',5390,0,12,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1457,'ZPU-MON-0457','ZUQENTRA View 25 FHD','ZUQENTRA','Monitors','Peripherals and Accessories','Monitors',5890,0,0,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1458,'ZPU-MON-0458','ZUQENTRA View 27 QHD','ZUQENTRA','Monitors','Peripherals and Accessories','Monitors',10490,0,7,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1459,'ZPU-MON-0459','ZUQENTRA View 29 QHD','ZUQENTRA','Monitors','Peripherals and Accessories','Monitors',12490,0,10,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1460,'ZPU-MON-0460','ZUQENTRA View 32 QHD','ZUQENTRA','Monitors','Peripherals and Accessories','Monitors',15490,0,2,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1461,'ZPU-MON-0461','ZUQENTRA View 24 100Hz','ZUQENTRA','Monitors','Peripherals and Accessories','Monitors',5890,0,15,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1462,'ZPU-MON-0462','ZUQENTRA View 24 144Hz','ZUQENTRA','Monitors','Peripherals and Accessories','Monitors',7490,0,7,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1463,'ZPU-MON-0463','ZUQENTRA View 27 144Hz','ZUQENTRA','Monitors','Peripherals and Accessories','Monitors',10490,0,9,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1464,'ZPU-MON-0464','ZUQENTRA View 27 165Hz','ZUQENTRA','Monitors','Peripherals and Accessories','Monitors',11990,0,11,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1465,'ZPU-MON-0465','ZUQENTRA View 27 240Hz','ZUQENTRA','Monitors','Peripherals and Accessories','Monitors',18490,0,10,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1466,'ZPU-MON-0466','ZUQENTRA View 32 165Hz','ZUQENTRA','Monitors','Peripherals and Accessories','Monitors',17490,0,6,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1467,'ZPU-MON-0467','ZUQENTRA View 34 UltraWide','ZUQENTRA','Monitors','Peripherals and Accessories','Monitors',20990,0,9,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1468,'ZPU-MON-0468','ZEVISION Pro 19 HD','ZEVISION','Monitors','Peripherals and Accessories','Monitors',3390,0,14,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1469,'ZPU-MON-0469','ZEVISION Pro 20 HD','ZEVISION','Monitors','Peripherals and Accessories','Monitors',3690,0,11,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1470,'ZPU-MON-0470','ZEVISION Pro 21 FHD','ZEVISION','Monitors','Peripherals and Accessories','Monitors',4390,0,12,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1471,'ZPU-MON-0471','ZEVISION Pro 22 FHD','ZEVISION','Monitors','Peripherals and Accessories','Monitors',4790,0,16,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1472,'ZPU-MON-0472','ZEVISION Pro 23 FHD','ZEVISION','Monitors','Peripherals and Accessories','Monitors',5190,0,10,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1473,'ZPU-MON-0473','ZEVISION Pro 24 FHD','ZEVISION','Monitors','Peripherals and Accessories','Monitors',5690,0,1,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1474,'ZPU-MON-0474','ZEVISION Pro 25 FHD','ZEVISION','Monitors','Peripherals and Accessories','Monitors',6190,0,14,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1475,'ZPU-MON-0475','ZEVISION Pro 27 QHD','ZEVISION','Monitors','Peripherals and Accessories','Monitors',10990,0,7,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1476,'ZPU-MON-0476','ZEVISION Pro 29 QHD','ZEVISION','Monitors','Peripherals and Accessories','Monitors',13090,0,12,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1477,'ZPU-MON-0477','ZEVISION Pro 32 QHD','ZEVISION','Monitors','Peripherals and Accessories','Monitors',16290,0,11,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1478,'ZPU-MON-0478','ZEVISION Pro 24 100Hz','ZEVISION','Monitors','Peripherals and Accessories','Monitors',6190,0,0,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1479,'ZPU-MON-0479','ZEVISION Pro 24 144Hz','ZEVISION','Monitors','Peripherals and Accessories','Monitors',7890,0,13,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1480,'ZPU-MON-0480','ZEVISION Pro 27 144Hz','ZEVISION','Monitors','Peripherals and Accessories','Monitors',10990,0,11,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1481,'ZPU-MON-0481','ZEVISION Pro 27 165Hz','ZEVISION','Monitors','Peripherals and Accessories','Monitors',12590,0,10,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1482,'ZPU-MON-0482','ZEVISION Pro 27 240Hz','ZEVISION','Monitors','Peripherals and Accessories','Monitors',19390,0,7,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1483,'ZPU-MON-0483','ZEVISION Pro 32 165Hz','ZEVISION','Monitors','Peripherals and Accessories','Monitors',18390,0,7,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1484,'ZPU-MON-0484','ZEVISION Pro 34 UltraWide','ZEVISION','Monitors','Peripherals and Accessories','Monitors',21990,0,8,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1485,'ZPU-MON-0485','ZYNOVIEW Edge 19 HD','ZYNOVIEW','Monitors','Peripherals and Accessories','Monitors',3090,0,6,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1486,'ZPU-MON-0486','ZYNOVIEW Edge 20 HD','ZYNOVIEW','Monitors','Peripherals and Accessories','Monitors',3390,0,9,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1487,'ZPU-MON-0487','ZYNOVIEW Edge 21 FHD','ZYNOVIEW','Monitors','Peripherals and Accessories','Monitors',3990,0,8,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1488,'ZPU-MON-0488','ZYNOVIEW Edge 22 FHD','ZYNOVIEW','Monitors','Peripherals and Accessories','Monitors',4390,0,8,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1489,'ZPU-MON-0489','ZYNOVIEW Edge 23 FHD','ZYNOVIEW','Monitors','Peripherals and Accessories','Monitors',4790,0,14,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1490,'ZPU-MON-0490','ZYNOVIEW Edge 24 FHD','ZYNOVIEW','Monitors','Peripherals and Accessories','Monitors',5190,0,1,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1491,'ZPU-MON-0491','ZYNOVIEW Edge 25 FHD','ZYNOVIEW','Monitors','Peripherals and Accessories','Monitors',5690,0,11,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1492,'ZPU-MON-0492','ZYNOVIEW Edge 27 QHD','ZYNOVIEW','Monitors','Peripherals and Accessories','Monitors',10090,0,9,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1493,'ZPU-MON-0493','ZYNOVIEW Edge 29 QHD','ZYNOVIEW','Monitors','Peripherals and Accessories','Monitors',11990,0,10,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1494,'ZPU-MON-0494','ZYNOVIEW Edge 32 QHD','ZYNOVIEW','Monitors','Peripherals and Accessories','Monitors',14890,0,11,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1495,'ZPU-MON-0495','ZYNOVIEW Edge 24 100Hz','ZYNOVIEW','Monitors','Peripherals and Accessories','Monitors',5690,0,3,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1496,'ZPU-MON-0496','ZYNOVIEW Edge 24 144Hz','ZYNOVIEW','Monitors','Peripherals and Accessories','Monitors',7190,0,14,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1497,'ZPU-MON-0497','ZYNOVIEW Edge 27 144Hz','ZYNOVIEW','Monitors','Peripherals and Accessories','Monitors',10090,0,10,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1498,'ZPU-MON-0498','ZYNOVIEW Edge 27 165Hz','ZYNOVIEW','Monitors','Peripherals and Accessories','Monitors',11490,0,7,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1499,'ZPU-MON-0499','ZYNOVIEW Edge 27 240Hz','ZYNOVIEW','Monitors','Peripherals and Accessories','Monitors',17790,0,6,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1500,'ZPU-MON-0500','ZYNOVIEW Edge 32 165Hz','ZYNOVIEW','Monitors','Peripherals and Accessories','Monitors',16790,0,8,(extract(epoch from now())*1000)::bigint,'["#fdf0c8","#b45f06"]'::jsonb),
(1501,'ZPU-PCG-0501','ZPU Gamer G1 Entry (Core X3-200, Vision VZ-160, 16GB DDR4, 512GB NVMe)','ZPU Builds','Pre-built PCs (Gaming)','Computer Systems','Gaming PCs',28990,0,6,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1502,'ZPU-PCG-0502','ZPU Gamer G2 Plus (Core X5-100, Vision VZ-180, 16GB DDR4, 512GB NVMe)','ZPU Builds','Pre-built PCs (Gaming)','Computer Systems','Gaming PCs',39990,0,5,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1503,'ZPU-PCG-0503','ZPU Gamer G3 Core (Core X5-200, Vision VZ-260, 16GB DDR5, 1TB NVMe)','ZPU Builds','Pre-built PCs (Gaming)','Computer Systems','Gaming PCs',56990,0,4,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1504,'ZPU-PCG-0504','ZPU Gamer G4 Pro (Core X7-100, Vision VZ-360, 32GB DDR5, 1TB NVMe)','ZPU Builds','Pre-built PCs (Gaming)','Computer Systems','Gaming PCs',74990,0,4,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1505,'ZPU-PCG-0505','ZPU Gamer G5 Elite (Core X7-200, Vision VZ-460, 32GB DDR5, 2TB NVMe)','ZPU Builds','Pre-built PCs (Gaming)','Computer Systems','Gaming PCs',94990,0,3,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1506,'ZPU-PCG-0506','ZPU Gamer G6 Extreme (Core X9-100, Vision VZ-560, 32GB DDR5, 2TB NVMe)','ZPU Builds','Pre-built PCs (Gaming)','Computer Systems','Gaming PCs',114990,0,2,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1507,'ZPU-PCG-0507','ZPU Gamer G7 Master (Core X9-200, Vision VZ-660, 64GB DDR5, 2TB NVMe)','ZPU Builds','Pre-built PCs (Gaming)','Computer Systems','Gaming PCs',139990,0,2,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1508,'ZPU-PCG-0508','ZPU Gamer G8 Ultimate (Core Z12-100, Vision VZ-860, 64GB DDR5, 4TB NVMe)','ZPU Builds','Pre-built PCs (Gaming)','Computer Systems','Gaming PCs',172990,0,1,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1509,'ZPU-PCG-0509','ZPU Gamer Combo G3 (G3 Core PC + 27in 144Hz monitor + keyboard + mouse)','ZPU Builds','Pre-built PCs (Gaming)','Computer Systems','Gaming PCs',69990,0,3,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1510,'ZPU-PCG-0510','ZPU Gamer Combo G4 (G4 Pro PC + 27in 165Hz monitor + mechanical keyboard + mouse + headset)','ZPU Builds','Pre-built PCs (Gaming)','Computer Systems','Gaming PCs',92990,0,0,(extract(epoch from now())*1000)::bigint,'["#fde0e0","#c62828"]'::jsonb),
(1511,'ZPU-PCO-0511','ZPU Office O1 Basic (Core X3-100, 8GB DDR4, 256GB NVMe)','ZPU Builds','Pre-built PCs (Office)','Computer Systems','Desktop PCs',16990,0,10,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1512,'ZPU-PCO-0512','ZPU Office O2 Standard (Core X3-200, 16GB DDR4, 512GB NVMe)','ZPU Builds','Pre-built PCs (Office)','Computer Systems','Desktop PCs',20990,0,9,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1513,'ZPU-PCO-0513','ZPU Office O3 Business (Core X5-100, 16GB DDR4, 512GB NVMe)','ZPU Builds','Pre-built PCs (Office)','Computer Systems','Desktop PCs',24990,0,8,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1514,'ZPU-PCO-0514','ZPU Office O4 Business Plus (Core X5-200, 16GB DDR5, 1TB NVMe)','ZPU Builds','Pre-built PCs (Office)','Computer Systems','Desktop PCs',34990,0,6,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1515,'ZPU-PCO-0515','ZPU Office O5 Power (Core X7-100, 32GB DDR5, 1TB NVMe)','ZPU Builds','Pre-built PCs (Office)','Computer Systems','Desktop PCs',45990,0,5,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1516,'ZPU-PCO-0516','ZPU Workstation W1 (Core X9-100, 32GB DDR5, 2TB NVMe)','ZPU Builds','Pre-built PCs (Office)','Computer Systems','Desktop PCs',62990,0,3,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1517,'ZPU-PCO-0517','ZPU Workstation W2 (Core Z12-100, 64GB DDR5, 2TB NVMe)','ZPU Builds','Pre-built PCs (Office)','Computer Systems','Desktop PCs',91990,0,2,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1518,'ZPU-PCO-0518','ZPU Office Combo Starter (O2 PC + 22in FHD monitor + keyboard + mouse)','ZPU Builds','Pre-built PCs (Office)','Computer Systems','Desktop PCs',26490,0,6,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1519,'ZPU-PCO-0519','ZPU Office Combo Pro (O4 PC + 24in FHD monitor + keyboard + mouse)','ZPU Builds','Pre-built PCs (Office)','Computer Systems','Desktop PCs',42490,0,4,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1520,'ZPU-PCO-0520','ZPU Office Combo Dual (O3 PC + two 22in FHD monitors + keyboard + mouse)','ZPU Builds','Pre-built PCs (Office)','Computer Systems','Desktop PCs',35990,0,3,(extract(epoch from now())*1000)::bigint,'["#e6f6f8","#0899b0"]'::jsonb),
(1521,'ZPU-LAP-0521','ZAVYBOOK Lite 14 (8GB, 256GB SSD)','ZAVYBOOK','Laptops','Computer Systems','Laptops',17990,0,12,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1522,'ZPU-LAP-0522','ZAVYBOOK Go 15 (Core X3, 8GB, 256GB SSD)','ZAVYBOOK','Laptops','Computer Systems','Laptops',21990,0,10,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1523,'ZPU-LAP-0523','ZAVYBOOK Go 15 (Core X5, 16GB, 512GB SSD)','ZAVYBOOK','Laptops','Computer Systems','Laptops',29990,0,8,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1524,'ZPU-LAP-0524','ZAVYBOOK Air 14 (Core X5, 16GB, 512GB SSD)','ZAVYBOOK','Laptops','Computer Systems','Laptops',35990,0,7,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1525,'ZPU-LAP-0525','ZAVYBOOK Air 14 (Core X7, 16GB, 1TB SSD)','ZAVYBOOK','Laptops','Computer Systems','Laptops',49990,0,5,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1526,'ZPU-LAP-0526','ZAVYBOOK Air 16 (Core X7, 32GB, 1TB SSD)','ZAVYBOOK','Laptops','Computer Systems','Laptops',62990,0,3,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1527,'ZPU-LAP-0527','ZENTOBOOK Work 14 (Prime P3, 8GB, 256GB SSD)','ZENTOBOOK','Laptops','Computer Systems','Laptops',23990,0,9,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1528,'ZPU-LAP-0528','ZENTOBOOK Work 14 (Prime P5, 16GB, 512GB SSD)','ZENTOBOOK','Laptops','Computer Systems','Laptops',33990,0,8,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1529,'ZPU-LAP-0529','ZENTOBOOK Work 15 (Prime P5, 16GB, 512GB SSD)','ZENTOBOOK','Laptops','Computer Systems','Laptops',36990,0,6,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1530,'ZPU-LAP-0530','ZENTOBOOK Pro 14 (Prime P7, 16GB, 1TB SSD)','ZENTOBOOK','Laptops','Computer Systems','Laptops',54990,0,4,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1531,'ZPU-LAP-0531','ZENTOBOOK Pro 14 (Prime P7, 32GB, 1TB SSD)','ZENTOBOOK','Laptops','Computer Systems','Laptops',64990,0,3,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1532,'ZPU-LAP-0532','ZENTOBOOK Pro 16 (Prime P9, 32GB, 2TB SSD)','ZENTOBOOK','Laptops','Computer Systems','Laptops',89990,0,2,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1533,'ZPU-LAP-0533','ZYKBOOK Strike 15 Gaming (Titan T5, Vision VZ-160, 16GB, 512GB SSD)','ZYKBOOK','Laptops','Computer Systems','Laptops',44990,0,5,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1534,'ZPU-LAP-0534','ZYKBOOK Strike 15 Gaming (Titan T5, Vision VZ-260, 16GB, 512GB SSD)','ZYKBOOK','Laptops','Computer Systems','Laptops',59990,0,4,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1535,'ZPU-LAP-0535','ZYKBOOK Strike 16 Gaming (Titan T7, Vision VZ-360, 16GB, 1TB SSD)','ZYKBOOK','Laptops','Computer Systems','Laptops',79990,0,3,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1536,'ZPU-LAP-0536','ZYKBOOK Strike 16 Gaming (Titan T7, Vision VZ-460, 32GB, 1TB SSD)','ZYKBOOK','Laptops','Computer Systems','Laptops',99990,0,2,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1537,'ZPU-LAP-0537','ZYKBOOK Vortex 17 Gaming (Titan T9, Vision VZ-660, 32GB, 2TB SSD)','ZYKBOOK','Laptops','Computer Systems','Laptops',149990,0,1,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(1538,'ZPU-LAP-0538','ZYKBOOK Vortex 18 Gaming (Titan T12, Vision VZ-860, 64GB, 2TB SSD)','ZYKBOOK','Laptops','Computer Systems','Laptops',219990,0,0,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(9001,'ZPU-SYS-9001','ZPU Office Desktop (ZAVYRON Core X3-100, 8GB, 256GB SSD)','ZPU Builds','Pre-built PCs (Office)','Computer Systems','Desktop PCs',19995,0,6,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(9002,'ZPU-SYS-9002','ZPU Student Desktop (ZENTOVA Prime P5-110, 16GB, 512GB SSD)','ZPU Builds','Pre-built PCs (Office)','Computer Systems','Desktop PCs',27995,0,4,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(9003,'ZPU-SYS-9003','ZPU Starter Gamer (ZAVYRON Core X5-100, ZQORIX Vision VZ-260, 16GB)','ZPU Builds','Pre-built PCs (Gaming)','Computer Systems','Gaming PCs',38995,0,3,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(9004,'ZPU-SYS-9004','ZPU Pro Gamer (ZENTOVA Prime P7-110, ZENQORA Phantom QX-450, 16GB)','ZPU Builds','Pre-built PCs (Gaming)','Computer Systems','Gaming PCs',54995,0,3,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(9005,'ZPU-SYS-9005','ZPU Elite Gamer (ZYKRON Titan T9-220, ZYVEXA Nova NX-840, 32GB)','ZPU Builds','Pre-built PCs (Gaming)','Computer Systems','Gaming PCs',94995,0,1,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(9006,'ZPU-SYS-9006','ZPU Book 15 (ZAVYRON Core X3-100, 8GB, 256GB)','ZPU Builds','Laptops','Computer Systems','Laptops',24995,0,5,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(9007,'ZPU-SYS-9007','ZPU Book 15 Plus (ZENTOVA Prime P5-110, 16GB, 512GB)','ZPU Builds','Laptops','Computer Systems','Laptops',33995,0,4,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(9008,'ZPU-SYS-9008','ZPU Book Gamer 15 (ZYKRON Titan T7-120, 16GB)','ZPU Builds','Laptops','Computer Systems','Laptops',58995,0,2,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(9009,'ZPU-SYS-9009','ZPU Keyboard and Mouse Combo (ZEPQORA Key K200, ZUMETRIX Click C200)','ZPU Builds','Bundles','Computer Systems','Bundles',995,0,20,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb),
(9010,'ZPU-SYS-9010','ZPU Gaming Bundle (Keyboard, Mouse, Headset, Mousepad)','ZPU Builds','Bundles','Computer Systems','Bundles',4995,0,8,(extract(epoch from now())*1000)::bigint,'["#dbeafe","#1d4ed8"]'::jsonb)
on conflict (id) do nothing;

-- Supplier brands: manager names and placeholder details (replace the placeholders with the real ones in the portal).
insert into public.suppliers (brand, contact, phone, email, address, lead_days, terms, notes) values
('ZAVENTRA','Alaric Venslow','+63 939 555 7697','alaric.venslow@zaventra.ph','11 Mindanao Ave, Pasig City, Philippines',11,'Cash on delivery','Ask for the latest price list with each order'),
('ZAVYBOOK','Kaelith Morvane','+63 979 555 3202','kaelith.morvane@zavybook.ph','120 Shaw Blvd, Davao City, Philippines',4,'Net 15','Ask for the latest price list with each order'),
('ZAVYRON','Darius Ellowen','+63 935 555 3376','darius.ellowen@zavyron.ph','98 Gil Puyat Ave, Makati City, Philippines',11,'Net 30','Orders placed before 2 PM ship the same day'),
('ZELVORA','Zayden Corveth','+63 943 555 3029','zayden.corveth@zelvora.ph','139 Jose Abad Santos St, Pasig City, Philippines',7,'Cash on delivery','Orders placed before 2 PM ship the same day'),
('ZENQORA','Elric Vantrell','+63 910 555 8290','elric.vantrell@zenqora.ph','105 Ayala Ave, Davao City, Philippines',8,'50% upfront','Orders placed before 2 PM ship the same day'),
('ZENTHRA','Theron Ashvale','+63 936 555 9620','theron.ashvale@zenthra.ph','181 Gil Puyat Ave, Makati City, Philippines',3,'Cash on delivery','Send resupply requests by email and confirm stock first'),
('ZENTOBOOK','Cassian Wrenford','+63 949 555 9284','cassian.wrenford@zentobook.ph','170 Gil Puyat Ave, Makati City, Philippines',5,'Net 15','Orders placed before 2 PM ship the same day'),
('ZENTOVA','Lucien Valcrest','+63 947 555 1477','lucien.valcrest@zentova.ph','44 Jose Abad Santos St, Pasig City, Philippines',11,'Net 30','Call the manager before sending large orders'),
('ZENTRAC','Evander Solmere','+63 931 555 1756','evander.solmere@zentrac.ph','62 Shaw Blvd, Quezon City, Philippines',11,'Net 15','Orders placed before 2 PM ship the same day'),
('ZENTRAVA','Riven Halvorn','+63 983 555 9705','riven.halvorn@zentrava.ph','11 Mindanao Ave, Pasig City, Philippines',5,'50% upfront','Call the manager before sending large orders'),
('ZENTRIXA','Cedric Norvale','+63 993 555 1674','cedric.norvale@zentrixa.ph','72 Ayala Ave, Davao City, Philippines',10,'Net 15','Send resupply requests by email and confirm stock first'),
('ZENVORA','Aeron Whitlock','+63 915 555 8909','aeron.whitlock@zenvora.ph','129 Mindanao Ave, Pasig City, Philippines',7,'Cash on delivery','Call the manager before sending large orders'),
('ZEPHYRIX','Tavian Roswell','+63 947 555 4773','tavian.roswell@zephyrix.ph','185 Mindanao Ave, Pasig City, Philippines',9,'50% upfront','Ask for the latest price list with each order'),
('ZEPQORA','Kieran Vossler','+63 972 555 5170','kieran.vossler@zepqora.ph','95 Shaw Blvd, Davao City, Philippines',8,'50% upfront','Orders placed before 2 PM ship the same day'),
('ZEPTRIX','Leoric Davenhall','+63 992 555 7670','leoric.davenhall@zeptrix.ph','54 Shaw Blvd, Davao City, Philippines',8,'Net 15','Orders placed before 2 PM ship the same day'),
('ZEVCORE','Silas Evermont','+63 968 555 6677','silas.evermont@zevcore.ph','37 Mindanao Ave, Pasig City, Philippines',11,'Cash on delivery','Orders placed before 2 PM ship the same day'),
('ZEVISION','Darien Westvale','+63 965 555 4674','darien.westvale@zevision.ph','69 Shaw Blvd, Davao City, Philippines',10,'50% upfront','Ask for the latest price list with each order'),
('ZEVNIX','Kaelen Thornwick','+63 974 555 2234','kaelen.thornwick@zevnix.ph','87 Shaw Blvd, Davao City, Philippines',10,'Cash on delivery','Call the manager before sending large orders'),
('ZEVTRON','Orlan Viremont','+63 994 555 7333','orlan.viremont@zevtron.ph','25 Jose Abad Santos St, Pasig City, Philippines',9,'50% upfront','Send resupply requests by email and confirm stock first'),
('ZOLTARA','Zevian Crosswell','+63 967 555 5338','zevian.crosswell@zoltara.ph','111 Shaw Blvd, Davao City, Philippines',12,'Cash on delivery','Orders placed before 2 PM ship the same day'),
('ZORQEN','Marcellus Veynor','+63 969 555 8083','marcellus.veynor@zorqen.ph','77 Osmena Blvd, Mandaluyong City, Philippines',4,'50% upfront','Ask for the latest price list with each order'),
('ZPU Builds','Alden Ravencroft','+63 930 555 9608','alden.ravencroft@zpubuilds.ph','10 Gil Puyat Ave, Makati City, Philippines',7,'Net 30','Ask for the latest price list with each order'),
('ZQORIX','Jareth Solvane','+63 953 555 2929','jareth.solvane@zqorix.ph','138 Jose Abad Santos St, Pasig City, Philippines',7,'Net 15','Ask for the latest price list with each order'),
('ZUCONNECT','Elian Stormwell','+63 921 555 5613','elian.stormwell@zuconnect.ph','78 Commerce Ave, Cebu City, Philippines',9,'Net 15','Send resupply requests by email and confirm stock first'),
('ZULINKA','Corvin Ashford','+63 998 555 8773','corvin.ashford@zulinka.ph','138 Osmena Blvd, Cebu City, Philippines',9,'Net 15','Send resupply requests by email and confirm stock first'),
('ZUMATRA','Vaelor Kingswell','+63 974 555 5170','vaelor.kingswell@zumatra.ph','28 Ortigas Ave, Iloilo City, Philippines',8,'Net 15','Orders placed before 2 PM ship the same day'),
('ZUMETRIX','Renwick Halcrest','+63 994 555 1528','renwick.halcrest@zumetrix.ph','105 Ayala Ave, Quezon City, Philippines',7,'50% upfront','Orders placed before 2 PM ship the same day'),
('ZUPHIXA','Azriel Fenmore','+63 949 555 7259','azriel.fenmore@zuphixa.ph','41 Commerce Ave, Mandaluyong City, Philippines',12,'Cash on delivery','Send resupply requests by email and confirm stock first'),
('ZUPHONIX','Torian Blackmere','+63 931 555 3680','torian.blackmere@zuphonix.ph','142 Ayala Ave, Quezon City, Philippines',3,'Net 30','Send resupply requests by email and confirm stock first'),
('ZUPHORIA','Valen Crestwood','+63 972 555 4157','valen.crestwood@zuphoria.ph','172 Commerce Ave, Cebu City, Philippines',11,'Net 15','Ask for the latest price list with each order'),
('ZUPIXEL','Maelis Thornvale','+63 927 555 3713','maelis.thornvale@zupixel.ph','192 Mindanao Ave, Pasig City, Philippines',9,'Net 15','Orders placed before 2 PM ship the same day'),
('ZUPTRON','Seraphine Vellmont','+63 974 555 7994','seraphine.vellmont@zuptron.ph','49 Shaw Blvd, Davao City, Philippines',10,'50% upfront','Ask for the latest price list with each order'),
('ZUPULSE','Elowen Marcrest','+63 994 555 2011','elowen.marcrest@zupulse.ph','48 Commerce Ave, Mandaluyong City, Philippines',8,'Net 15','Orders placed before 2 PM ship the same day'),
('ZUQENTRA','Lysandra Corvane','+63 980 555 2032','lysandra.corvane@zuqentra.ph','197 Ortigas Ave, Makati City, Philippines',9,'Cash on delivery','Orders placed before 2 PM ship the same day'),
('ZUVENTIX','Aveline Westmore','+63 939 555 3219','aveline.westmore@zuventix.ph','181 Commerce Ave, Mandaluyong City, Philippines',12,'Cash on delivery','Ask for the latest price list with each order'),
('ZYBRIDGE','Calista Venshire','+63 968 555 6441','calista.venshire@zybridge.ph','165 Jose Abad Santos St, Pasig City, Philippines',3,'Cash on delivery','Ask for the latest price list with each order'),
('ZYGLIDE','Isolde Ravelle','+63 932 555 4692','isolde.ravelle@zyglide.ph','13 Gil Puyat Ave, Makati City, Philippines',9,'Cash on delivery','Ask for the latest price list with each order'),
('ZYKBOOK','Evelisse Norwyn','+63 949 555 6978','evelisse.norwyn@zykbook.ph','183 Ortigas Ave, Iloilo City, Philippines',12,'50% upfront','Send resupply requests by email and confirm stock first'),
('ZYKRON','Arielle Stormvale','+63 923 555 2576','arielle.stormvale@zykron.ph','118 Ortigas Ave, Makati City, Philippines',11,'Net 30','Send resupply requests by email and confirm stock first'),
('ZYMBORA','Virella Ashbourne','+63 914 555 3869','virella.ashbourne@zymbora.ph','174 Mindanao Ave, Pasig City, Philippines',7,'Net 15','Send resupply requests by email and confirm stock first'),
('ZYNCORE','Celestine Morvale','+63 950 555 6033','celestine.morvale@zyncore.ph','22 Commerce Ave, Cebu City, Philippines',9,'Net 15','Orders placed before 2 PM ship the same day'),
('ZYNOVAIR','Althea Vossmere','+63 972 555 9906','althea.vossmere@zynovair.ph','186 Ortigas Ave, Iloilo City, Philippines',6,'Net 30','Ask for the latest price list with each order'),
('ZYNOVIEW','Mirelle Davencrest','+63 981 555 1852','mirelle.davencrest@zynoview.ph','55 Ortigas Ave, Makati City, Philippines',9,'50% upfront','Call the manager before sending large orders'),
('ZYNTARA','Evelina Crossmere','+63 919 555 4657','evelina.crossmere@zyntara.ph','73 Mindanao Ave, Pasig City, Philippines',11,'50% upfront','Call the manager before sending large orders'),
('ZYNTRIX','Thalia Wrenvale','+63 980 555 6667','thalia.wrenvale@zyntrix.ph','199 Osmena Blvd, Mandaluyong City, Philippines',6,'Cash on delivery','Send resupply requests by email and confirm stock first'),
('ZYQORA','Zariah Bellmont','+63 916 555 6569','zariah.bellmont@zyqora.ph','163 Osmena Blvd, Cebu City, Philippines',7,'Cash on delivery','Send resupply requests by email and confirm stock first'),
('ZYROVEX','Elara Whitmere','+63 949 555 9273','elara.whitmere@zyrovex.ph','184 Osmena Blvd, Cebu City, Philippines',9,'Net 30','Send resupply requests by email and confirm stock first'),
('ZYVEXA','Novelle Crestfall','+63 947 555 6010','novelle.crestfall@zyvexa.ph','113 Gil Puyat Ave, Iloilo City, Philippines',8,'Cash on delivery','Send resupply requests by email and confirm stock first'),
('ZYVORA','Amaris Solveth','+63 921 555 7188','amaris.solveth@zyvora.ph','186 Gil Puyat Ave, Makati City, Philippines',7,'Net 30','Ask for the latest price list with each order')
on conflict (brand) do update set
  contact = excluded.contact, phone = excluded.phone, email = excluded.email, address = excluded.address,
  lead_days = excluded.lead_days, terms = excluded.terms, notes = excluded.notes
where suppliers.contact = '' and suppliers.phone = '' and suppliers.email = '' and suppliers.address = '';
-- (Only fills in suppliers that are still blank, so it never overwrites details you edited in the portal.)
