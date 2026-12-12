-- K-Pop Haven PH: seed.sql
-- Run once, after schema.sql. Sample data from the Figma Make file.
-- No login accounts or passwords. Recorded as load_figma_make_sample_data.
-- BEGIN
with seed(ord, name, category, group_name, supplier, price, s, t, b) as (values
 (1,'ROMANCE : UNTOLD','Albums','ENHYPEN','HYBE Labels',1890,9,7,8),
 (2,'SEVENTEEN Lightstick V3','Lightsticks','SEVENTEEN','PLEDIS Entertainment',3250,2,1,2),
 (3,'BLACKPINK Photocard Set','Collectibles','BLACKPINK','YG Entertainment',580,12,14,16),
 (4,'BTS Proof Album','Albums','BTS','BIGHIT MUSIC',2190,0,3,5),
 (5,'ATE Album Set','Albums','STRAY KIDS','JYP Entertainment',2740,7,5,6),
 (6,'Candybong Infinity','Lightsticks','TWICE','JYP Entertainment',3200,1,2,4),
 (7,'Armageddon Album','Albums','aespa','SM Entertainment',1450,6,4,6),
 (8,'DREAM( )SCAPE Album','Albums','NCT DREAM','SM Entertainment',1320,3,3,5),
 (9,'IVE SWITCH Album','Albums','IVE','Starship Entertainment',1350,8,5,7),
 (10,'EASY Album','Albums','LE SSERAFIM','SOURCE MUSIC',1490,4,0,5),
 (11,'minisode 3: TOMORROW','Albums','TXT','BIGHIT MUSIC',1550,5,4,5),
 (12,'How Sweet Album','Albums','NewJeans','ADOR',1290,1,1,2)
), added as (
 insert into public.products (name, category, group_name, supplier, price)
 select name, category, group_name, supplier, price from seed order by ord
 returning id, name
)
insert into public.inventory (product_id, branch, stock)
select a.id, v.branch, v.stock from added a join seed using (name)
cross join lateral (values ('Silay',s),('Talisay',t),('Bacolod',b)) v(branch, stock);

insert into public.customers (name, email) values
 ('Mika Santos','mika@email.com'),('Anne Villareal','anne@email.com'),('Jae Lim','jae@email.com'),('Celine Yu','celine@email.com');

insert into public.orders (order_no, customer_id, customer_name, status, order_date)
select v.no, c.id, v.cust, v.status, v.d::date from (values
 ('#KPH-1048','Mika Santos','Processing','2025-05-24'),
 ('#KPH-1047','Anne Villareal','Paid','2025-05-24'),
 ('#KPH-1046','Jae Lim','Shipped','2025-05-23'),
 ('#KPH-1045','Celine Yu','Pending','2025-05-23'),
 ('#KPH-1044','Kyla Reyes','Ready for Pickup','2025-05-22')
) v(no, cust, status, d) left join public.customers c on c.name = v.cust;

insert into public.order_items (order_id, product_id, item_name, unit_price)
select o.id, p.id, v.item, v.price from (values
 ('#KPH-1048','ROMANCE : UNTOLD','ROMANCE : UNTOLD',1890),
 ('#KPH-1047','SEVENTEEN Lightstick V3','SEVENTEEN Lightstick V3',3250),
 ('#KPH-1046','ATE Album Set','ATE Album Set',2740),
 ('#KPH-1045','BLACKPINK Photocard','BLACKPINK Photocard Set',580),
 ('#KPH-1044','BTS Proof Album','BTS Proof Album',2190)
) v(no, item, product, price)
join public.orders o on o.order_no = v.no
join public.products p on p.name = v.product;

insert into public.vouchers (code, discount, minimum_spend, uses, max_uses, status) values
 ('WELCOME10','10% off',1000,84,200,'Active'),
 ('FREESHIP25','Free shipping',2500,36,100,'Active'),
 ('HAVEN200','₱200 off',2000,100,100,'Expired'),
 ('NEWALBUM15','15% off albums',1500,12,50,'Scheduled');
