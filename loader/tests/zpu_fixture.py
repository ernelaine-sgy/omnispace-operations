"""Fictional ZPU Computers PH rows, copied from the ZPU 020 test harness (run_zpu_tests.py). Made-up data only."""
import json
from decimal import Decimal, ROUND_HALF_UP
from datetime import datetime, timedelta, timezone

C = Decimal("0.01")
def ex(p): return (Decimal(p) / Decimal("1.12")).quantize(C, rounding=ROUND_HALF_UP)
def m(x): return str(Decimal(x).quantize(C, rounding=ROUND_HALF_UP))
def ms_utc(s):  # 'YYYY-MM-DDTHH:MM:SS.mmm' Manila local -> epoch ms
    d = datetime.strptime(s, "%Y-%m-%dT%H:%M:%S.%f").replace(tzinfo=timezone(timedelta(hours=8)))
    return int(d.timestamp() * 1000)

FINGERPRINT = """
select md5(string_agg(x, '|' order by x)) from (
  select 'col:'||table_schema||'.'||table_name||'.'||column_name||':'||data_type||':'||coalesce(column_default,'')||':'||is_nullable as x
    from information_schema.columns where table_schema in ('public','omnispace') {colfilter}
  union all select 'trg:'||c.relname||'.'||t.tgname||':'||pg_get_triggerdef(t.oid) from pg_trigger t join pg_class c on c.oid=t.tgrelid
    join pg_namespace n on n.oid=c.relnamespace where n.nspname in ('public','omnispace') and not t.tgisinternal {trgfilter}
  union all select 'fn:'||p.proname||':'||md5(pg_get_functiondef(p.oid))||':'||coalesce(array_to_string(p.proacl,','),'')
    from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname in ('public','omnispace')
  union all select 'pol:'||tablename||'.'||policyname||':'||coalesce(qual,'')||':'||coalesce(with_check,'') from pg_policies
    where schemaname in ('public','omnispace')
  union all select 'view:'||schemaname||'.'||viewname||':'||md5(definition) from pg_views where schemaname in ('public','omnispace')
  union all select 'acl:'||n.nspname||'.'||c.relname||':'||coalesce(array_to_string(c.relacl,','),'') from pg_class c
    join pg_namespace n on n.oid=c.relnamespace where n.nspname in ('public','omnispace') and c.relkind in ('r','v')
  union all select 'con:'||conrelid::regclass::text||'.'||conname||':'||pg_get_constraintdef(oid) from pg_constraint
    where connamespace in (select oid from pg_namespace where nspname in ('public','omnispace'))
) s;"""
def fp(db, after010=False):
    colf = "and column_name <> 'omnispace_updated_at'" if after010 else ""
    trgf = "and t.tgname not like 'omnispace_%'" if after010 else ""
    return q(db, FINGERPRINT.format(colfilter=colf, trgfilter=trgf))

# ------------------------------------------------------------------ fictional data
BUYER = "11111111-1111-4111-8111-111111111111"
STAFF = "22222222-2222-4222-8222-222222222222"
SYNC = "33333333-3333-4333-8333-333333333333"
OTHER = "44444444-4444-4444-8444-444444444444"
PII = ["Test Buyer Alpha", "buyer.alpha@example.invalid", "09170000001", "12 Fictional St", "Walkin Person Zeta",
       "zeta@example.invalid", "09179999999", "99 Imaginary Rd", "Staff Person Gamma", "8765", "4321"]
PRODUCTS = [  # id, sku, name, brand, category, subcategory, price, stock
    (101, "ZT-CPU-1", "Test CPU 6-core", "FictaChip", "Components", "Processors", "999.99", 40),
    (102, "ZT-RAM-16", "Test RAM 16GB", "MemoFake", "Components", "Memory", "100.00", 50),
    (103, "ZT-CBL-1", "Test Cable", "WireNot", "Accessories", "Cables", "1.12", 500),
    (104, "ZT-STK-1", "Test Sticker", "WireNot", "Accessories", "Misc", "0.01", 900),
    (105, "ZT-GPU-1", "Test GPU 12GB", "PixelFake", "Components", "Graphics", "12345.67", 10),
    (106, "ZT-OLD-1", "Test Discontinued Fan", "WireNot", "Accessories", "Cooling", "0.00", 0),
    (107, "ZT-DEL-1", "Test Product To Delete", "WireNot", "Accessories", "Misc", "250.00", 3),
]
# key: (no, status, pay label, Manila time, items [(pid or None, name, qty, price, parts)])
ORDERS = [
    (2001, "Completed", "Cash on Delivery", "2026-12-08T10:15:00.000", [(101, "Test CPU 6-core", 3, "999.99"), (102, "Test RAM 16GB", 2, "100.00")]),
    (2002, "Completed", "GCash (Paid) ••8765", "2026-12-10T23:59:59.999", [(103, "Test Cable", 7, "1.12"), (104, "Test Sticker", 13, "0.01")]),
    (2003, "Completed", "Credit Card - BDO (Paid) ••4321", "2026-12-11T00:00:00.000", [(105, "Test GPU 12GB", 1, "12345.67")]),
    (2004, "Out for delivery", "PayMaya (Paid) ••1234", "2026-12-11T09:00:00.000", [(101, "Test CPU 6-core", 1, "999.99")]),
    (2005, "Cancelled", "Debit Card - RCBC (Paid) ••5555", "2026-12-11T10:00:00.000", [(102, "Test RAM 16GB", 1, "100.00")]),
    (2006, "Completed", "BPI (Paid) ••0001", "2026-12-12T14:30:00.000", [(None, "Custom PC Build - Gamer", 1, "15000.00")]),
    (2007, "Shipped", "Cash on Delivery", "2026-12-12T15:00:00.000", [(103, "Test Cable", 1, "1.12")]),
    (2008, "Completed", "Zoltix Pay (Paid) ••7777", "2026-12-12T16:00:00.000", [(107, "Test Product To Delete", 2, "250.00"), (102, "Test RAM 16GB", 1, "100.00")]),
    (2009, "Completed", "Cash on Delivery", "2026-12-13T08:00:00.000", [(102, "Test RAM 16GB", 4, "100.00")]),  # test order, excluded later
    (2010, "Processing", "Bank Transfer (Paid) ••2222", "2026-12-13T09:00:00.000", [(101, "Test CPU 6-core", 1, "999.99")]),
]

def seed_sql():
    pid_sql = ",".join(f"({i},'{s}','{n}','{b}','{c}','{c}','{sc}',{p},{st})" for i, s, n, b, c, sc, p, st in PRODUCTS)
    sql = f"""
insert into auth.users(id,email,raw_user_meta_data) values
 ('{BUYER}','buyer.alpha@example.invalid','{{"full_name":"Test Buyer Alpha","mobile":"09170000001"}}'),
 ('{STAFF}','staff.gamma@example.invalid','{{"full_name":"Staff Person Gamma"}}'),
 ('{SYNC}','sync@example.invalid','{{}}'),('{OTHER}','other@example.invalid','{{}}');
update public.profiles set role='staff' where id='{STAFF}';
insert into public.products(id,sku,name,brand,cat,category,subcategory,price,stock) values {pid_sql};
-- purchase order 5001 received: real cost for product 101 (VAT-inclusive 700.00) and an expense row
insert into public.purchase_orders(no,brand,items,total,status,ts,received_ts)
values (5001,'FictaChip','[{{"pid":101,"name":"Test CPU 6-core","q":10,"cost":"700.00"}}]',7000,'Ordered',{ms_utc('2026-12-01T09:00:00.000')},{ms_utc('2026-12-02T09:00:00.000')});
update public.purchase_orders set status='Received' where no=5001;
insert into public.expenses(expense_date,category,description,amount,vat_amount) values
 ('2026-12-05','Utilities','Electricity for Staff Person Gamma desk',1120.00,120.00),
 ('2026-12-06','Rent','Store rent',5000.00,0);
"""
    for no, st, pay, t, items in ORDERS:
        its = []
        for pid, name, qty, price in items:
            d = {"name": name, "q": qty, "price": price}
            if pid: d["pid"] = pid
            if pid is None: d["parts"] = [{"pid": 101, "qty": 1}, {"pid": 102, "qty": 2}]
            its.append(d)
        sql += (f"insert into public.orders(no,ref,user_id,customer,email,phone,address,pay,total,status,ts,items) values "
                f"({no},'ZPU-{no}','{BUYER}','Test Buyer Alpha','buyer.alpha@example.invalid','09170000001','12 Fictional St',"
                f"'{pay}',{sum(Decimal(p) * q for _, _, q, p in items)},'{st}',{ms_utc(t)},'{json.dumps(its)}'::jsonb);\n")
    # auto_process_new_order turns Pending into Processing; put the intended statuses back
    sql += "".join(f"update public.orders set status='{st}' where no={no} and status<>'{st}';\n" for no, st, *_ in ORDERS)
    # returns: line ids are looked up by (order_no, line_no)
    sql += """
insert into public.order_returns(order_no,order_item_id,product_id,qty,reason,status,refund_amount,processed_ts,requested_ts)
select 2001, id, product_id, 1, 'Buyer Test Buyer Alpha said it was broken', 'Refunded', 999.99, %d, %d from public.order_items where order_no=2001 and line_no=1;
insert into public.order_returns(order_no,order_item_id,product_id,qty,reason,status,refund_amount,processed_ts,requested_ts)
select 2001, id, product_id, 1, 'wrong size', 'Returned', 100.00, null, %d from public.order_items where order_no=2001 and line_no=2;
insert into public.order_returns(order_no,order_item_id,product_id,qty,reason,status,refund_amount,requested_ts)
select 2003, id, product_id, 1, 'changed mind', 'Rejected', 12345.67, %d from public.order_items where order_no=2003;
insert into public.order_returns(order_no,order_item_id,product_id,qty,reason,status,refund_amount,requested_ts)
select 2002, id, product_id, 2, 'pending one', 'Requested', 2.24, %d from public.order_items where order_no=2002 and line_no=1;
""" % (ms_utc("2026-12-09T11:00:00.000"), ms_utc("2026-12-09T10:00:00.000"), ms_utc("2026-12-09T12:00:00.000"),
       ms_utc("2026-12-12T10:00:00.000"), ms_utc("2026-12-12T11:00:00.000"))
    return sql

PLACE_ORDER_SQL = f"""set request.jwt.claims = '{{"sub":"{BUYER}","role":"authenticated"}}';
  select public.place_order('Walkin Person Zeta','zeta@example.invalid','09170000001','99 Imaginary Rd','Cash on Delivery',
    '[{{"pid":102,"qty":1}},{{"pid":103,"qty":2}}]'::jsonb);"""
