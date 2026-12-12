-- Constructed test data on top of the real seed.sql (5 orders, 12 products, 4 customers).
-- Not read from the live KpopHAVEN database. Triggers are paused so updated_at is exact.
begin;
alter table public.orders disable trigger trg_omnispace_updated_at;
alter table public.order_items disable trigger trg_omnispace_updated_at;
alter table public.products disable trigger trg_omnispace_updated_at;

insert into public.orders (order_no, customer_id, customer_name, status, branch, order_date, updated_at)
select v.no, c.id, v.cust, v.st, v.br, v.d::date, v.ts::timestamptz from (values
 ('#KPH-2001','Mika Santos',   'Paid',      'Silay',   '2025-05-25','2025-05-25 10:00:00+08'),
 ('#KPH-2002','Walk-in customer', 'Shipped','Bacolod', '2025-05-25','2025-05-25 10:00:00+08'),
 ('#KPH-2003','Jae Lim',       'Cancelled', 'Talisay', '2025-05-26','2025-05-26 11:30:00+08'),
 ('#KPH-2004','Anne Villareal','Pending',   null,      '2025-05-26','2025-05-26 11:30:00+08'),
 ('#KPH-2005','Celine Yu',     'Ready for Pickup','Silay','2025-05-27','2025-05-27 09:15:00.250+08')
) v(no,cust,st,br,d,ts) left join public.customers c on c.name = v.cust;

insert into public.order_items (order_id, product_id, item_name, quantity, unit_price, updated_at)
select o.id, p.id, v.item, v.q, v.price, o.updated_at from (values
 ('#KPH-2001','ROMANCE : UNTOLD','ROMANCE : UNTOLD',2,1890.00),
 ('#KPH-2001','BLACKPINK Photocard Set','BLACKPINK Photocard Set',3,580.00),
 ('#KPH-2002','Armageddon Album','Armageddon Album',1,1450.00),
 ('#KPH-2003','SEVENTEEN Lightstick V3','SEVENTEEN Lightstick V3',1,3250.00),
 ('#KPH-2004','BTS Proof Album','BTS Proof Album',4,2190.00),
 ('#KPH-2005','IVE SWITCH Album','IVE SWITCH Album',1,1350.00)
) v(no,item,product,q,price)
join public.orders o on o.order_no = v.no join public.products p on p.name = v.product;

-- a product that is later deleted: its order line keeps the name but loses product_id
insert into public.products (name, category, group_name, supplier, price, updated_at)
  values ('DISCONTINUED TEST ALBUM','Albums','TEST','Test Supplier',999.00, '2025-05-20 00:00:00+08');
insert into public.orders (order_no, customer_id, customer_name, status, branch, order_date, updated_at)
  values ('#KPH-2006', null, 'Walk-in customer', 'Paid', 'Bacolod', '2025-05-27', '2025-05-27 09:15:00.250+08');
insert into public.order_items (order_id, product_id, item_name, quantity, unit_price, updated_at)
  select o.id, p.id, p.name, 2, 999.00, o.updated_at from public.orders o, public.products p
  where o.order_no = '#KPH-2006' and p.name = 'DISCONTINUED TEST ALBUM';
delete from public.products where name = 'DISCONTINUED TEST ALBUM';

-- product price changed after an order was placed (line must keep the price paid)
update public.products set price = 600.00, updated_at = '2025-05-28 08:00:00+08' where name = 'BLACKPINK Photocard Set';

alter table public.orders enable trigger trg_omnispace_updated_at;
alter table public.order_items enable trigger trg_omnispace_updated_at;
alter table public.products enable trigger trg_omnispace_updated_at;
commit;
