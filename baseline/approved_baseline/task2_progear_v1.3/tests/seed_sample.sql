-- Constructed sample data for the ProGear adapter tests. Not real ProGear data.
begin;
insert into public.brands (name) values ('Apex'), ('Volt');
insert into public.products (department_id, brand_id, name, slug) values
  ((select id from public.departments where name = 'Sports Footwear'),  (select id from public.brands where name = 'Apex'), 'Court Runner Shoe', 'court-runner'),
  ((select id from public.departments where name = 'Sports Equipment'), (select id from public.brands where name = 'Volt'), 'Pro Racket',        'pro-racket'),
  ((select id from public.departments where name = 'Sports Apparel'),   null,                                             'Team Jersey',       'team-jersey');
insert into public.product_variants (product_id, sku, size, color, price) values
  ((select id from public.products where slug = 'court-runner'), 'CR-9-BLK', '9', 'Black', 1500.00),
  ((select id from public.products where slug = 'pro-racket'),   'PR-1',      null, null,   800.00),
  ((select id from public.products where slug = 'team-jersey'),  'TJ-M',      'M',  'Red',  500.00);

insert into public.suppliers (name) values ('Sample Supplier');
insert into public.purchases (supplier_id, purchase_number, purchase_date, status) values
  (1, 'PO-1', '2026-11-01', 'Received'),
  (1, 'PO-2', '2026-12-01', 'Received'),
  (1, 'PO-3', '2026-12-02', 'Ordered'),     -- not received: gives no cost
  (1, 'PO-4', '2026-12-08', 'Received');
insert into public.purchase_items (purchase_id, variant_id, quantity, unit_cost) values
  ((select id from public.purchases where purchase_number='PO-1'), (select id from public.product_variants where sku='CR-9-BLK'), 50, 600.00),
  ((select id from public.purchases where purchase_number='PO-1'), (select id from public.product_variants where sku='PR-1'),     50, 300.00),
  ((select id from public.purchases where purchase_number='PO-2'), (select id from public.product_variants where sku='CR-9-BLK'), 50, 650.00),
  ((select id from public.purchases where purchase_number='PO-3'), (select id from public.product_variants where sku='TJ-M'),     50, 200.00),
  ((select id from public.purchases where purchase_number='PO-4'), (select id from public.product_variants where sku='CR-9-BLK'), 50, 700.00);

insert into public.customers (full_name, email) values ('Sample Customer One', 'one@example.com'), ('Sample Customer Two', 'two@example.com');

insert into public.sales (customer_id, order_number, order_date, status, payment_method, discount) values
  (1,    'PSG-0001', '2026-12-05 10:00:00+08', 'Completed',        'GCash', 100.00),
  (null, 'PSG-0002', '2026-12-09 14:00:00+08', 'Pending',          'Cash',    0.00),
  (2,    'PSG-0003', '2026-12-09 15:30:00+08', 'Cancelled',        'Cash',    0.00),
  (2,    'PSG-0004', '2026-12-09 16:00:00+08', 'Completed',        'Cash', 5000.00),   -- discount above gross: refused
  (2,    'PSG-0005', '2026-12-09 17:00:00+08', 'Completed',        'Cash',    0.00),   -- variant with no cost: withheld
  (null, 'PSG-0006', '2026-12-09 18:00:00+08', 'Ready for Pickup', 'Cash',    0.01),   -- 1 centavo over 3 lines
  (1,    'PSG-0007', '2026-12-09 19:00:00+08', 'Completed',        'GCash', 100.00);   -- 100.00 over 3 equal lines

create temporary table _v on commit drop as select sku, id from public.product_variants;
create temporary table _s on commit drop as select order_number, id from public.sales;
insert into public.sale_items (sale_id, variant_id, quantity, unit_price, subtotal)
select (select id from _s where order_number = o), (select id from _v where sku = k), q, p, q * p
from (values
  ('PSG-0001','CR-9-BLK',2,1500.00), ('PSG-0001','PR-1',1,800.00),
  ('PSG-0002','CR-9-BLK',1,1500.00),
  ('PSG-0003','PR-1',2,800.00),
  ('PSG-0004','PR-1',1,800.00),
  ('PSG-0005','TJ-M',1,500.00),
  ('PSG-0006','PR-1',1,800.00), ('PSG-0006','PR-1',1,800.00), ('PSG-0006','PR-1',1,800.00),
  ('PSG-0007','CR-9-BLK',1,1500.00), ('PSG-0007','CR-9-BLK',1,1500.00), ('PSG-0007','CR-9-BLK',1,1500.00)
) as t(o, k, q, p);

insert into public.returns (sale_id, return_number, return_date, reason, status, refund_amount) values
  ((select id from _s where order_number='PSG-0001'), 'RET-0001', '2026-12-12 11:00:00+08', 'Wrong size', 'Approved', 1500.00),
  ((select id from _s where order_number='PSG-0007'), 'RET-0002', '2026-12-12 12:00:00+08', 'Changed mind', 'Pending', 0.00);
insert into public.return_items (return_id, sale_item_id, quantity, restock)
select (select id from public.returns where return_number = r),
       (select si.id from public.sale_items si join public.sales s on s.id = si.sale_id
         join public.product_variants v on v.id = si.variant_id
         where s.order_number = o and v.sku = k order by si.id limit 1), 1, true
from (values ('RET-0001','PSG-0001','CR-9-BLK'), ('RET-0001','PSG-0001','PR-1'), ('RET-0002','PSG-0007','CR-9-BLK')) as t(r, o, k);
commit;
