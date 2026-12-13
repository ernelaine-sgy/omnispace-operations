"""TEST ONLY: fictional K-POP HAVEN PH catalog and orders, copied from the KPOP 020 test harness
(omnispace-verification/kpop-020/tests/run_020_tests.py) so the loader is tested on the same data.
Every row is made up."""
import base64, random, uuid

U = lambda name: str(uuid.uuid5(uuid.NAMESPACE_URL, "kpop-test/" + name))
def b64key(o, v):
    return base64.urlsafe_b64encode(uuid.UUID(o).bytes + uuid.UUID(v).bytes).decode().rstrip("=")
def cents(c): return f"{c // 100}.{c % 100:02d}"

# ------------------------------------------------------------------ fictional catalog and orders
BR = [("BCD", "Bacolod"), ("TAL", "Talisay"), ("SIL", "Silay")]
VARIANTS = {   # key: (product, label, sku, price_c, is_default, origin)
    "v_alb_std": ("p_album", "Standard", "TST-ALB-STD", 58000, True, "production"),
    "v_alb_dlx": ("p_album", "Deluxe", "TST-ALB-DLX", 99000, False, "production"),
    "v_lgt":     ("p_light", "Ver. 2", "TST-LGT-2", 185000, True, "production"),
    "v_card":    ("p_card", "Random", "TST-CRD-R", 5000, True, "production"),
    "v_free":    ("p_card", "Free gift", "TST-CRD-FREE", 0, False, "production"),
    "v_card_b":  ("p_card", "Set B", "TST-CRD-B", 5000, False, "production"),
    "v_devref":  ("p_devref", "Standard", "TST-DEV-REF", 35000, True, "development"),
    "v_devonly": ("p_devonly", "Standard", "TST-DEV-ONLY", 12000, True, "development"),
    "v_demo":    ("p_demo", "Standard", "TST-DEMO", 20000, True, "production"),
    "v_unsold":  ("p_album", "Signed", "TST-ALB-SGN", 150000, False, "production"),
}
PRODUCTS = {"p_album": ("Fictional Album", "albums", "a1", "production"),
            "p_light": ("Fictional Lightstick", "merch", "a2", "production"),
            "p_card": ("Fictional Photocard", "merch", "a1", "production"),
            "p_devref": ("Dev Referenced Poster", "merch", "a2", "development"),
            "p_devonly": ("Dev Only Poster", "merch", "a2", "development"),
            "p_demo": ("Internal Demo Item", "merch", None, "production")}
ORDERS = [  # key, origin, fulfillment, walk_in, method, payment, placed (Manila), discount, shipping, lines, extra
    ("o1", "approved_import", "completed", True, "pickup", "cash_pickup", "2026-12-10 10:00:00", 1000, 0,
     [("v_alb_std", 1), ("v_alb_dlx", 1), ("v_card", 3)], {}),
    ("o2", "approved_import", "completed", False, "delivery", "gcash", "2026-12-10 12:30:00", 0, 18000,
     [("v_card", 2), ("v_free", 1)], {}),   # shipping (180.00) above the order's goods (100.00)
    ("o3", "production", "shipped", False, "delivery", "bank_transfer", "2026-12-10 23:59:59.999", 7, 18000,
     [("v_alb_std", 1), ("v_card", 1), ("v_free", 1), ("v_alb_dlx", 2)], {}),
    ("o4", "approved_import", "completed", False, "delivery", "maya", "2026-12-11 00:00:00", 0, 18000,
     [("v_lgt", 1)], {}),
    ("o3t", "approved_import", "completed", False, "delivery", "gcash", "2026-12-10 23:59:59.999", 1, 18001,
     [("v_card", 1), ("v_card_b", 1)], {}),   # two equal lines: the odd centavo of discount and shipping must go to line 1
    ("o4c", "approved_import", "cancelled", False, "delivery", "maya", "2026-12-11 08:00:00", 0, 18000,
     [("v_lgt", 1)], {}),
    ("o5", "approved_import", "placed", False, "delivery", "maya", "2026-12-11 09:15:00", 500, 18000,
     [("v_card", 2), ("v_devref", 1)], {}),
    ("o6", "development", "completed", True, "pickup", "cash_pickup", "2026-11-30 11:00:00", 0, 0,
     [("v_devonly", 1)], {}),
    ("o7", None, "completed", True, "pickup", "gcash", "2026-12-11 11:30:00", 0, 0, [("v_card", 1)], {}),
    ("o8", "approved_import", "completed", True, "pickup", "gcash", "2026-12-11 12:00:00", 0, 0,
     [("v_demo", 1)], {"internal_demo": True}),
    ("o9", "approved_import", "completed", False, "delivery", "cod", "2026-12-12 08:00:00", 0, 18001,
     [("v_free", 3), ("v_free", 0)], {}),   # zero-gross order: shipping split by quantity (second entry dropped)
    ("o10", "approved_import", "completed", True, "pickup", "gcash", "2026-12-12 09:00:00", 60000, 0,
     [("v_alb_std", 1)], {"subtotal": 100000}),  # discount above the lines' gross: refused, withheld
    ("o11", "approved_import", "processing", True, "pickup", "gcash", "2026-12-12 10:00:00", 0, 0,
     [("v_alb_std", 1)], {}),
    ("o12", "approved_import", "packed", False, "delivery", "gcash", "2026-12-12 10:01:00", 0, 18000,
     [("v_alb_std", 1)], {}),
    ("o13", "approved_import", "ready_for_pickup", True, "pickup", "gcash", "2026-12-12 10:02:00", 0, 0,
     [("v_alb_std", 1)], {}),
]
import random
rnd = random.Random(20261213)
for n in range(14, 60):   # bulk orders in one transaction: identical change stamps, for paging ties
    vs = rnd.sample(["v_alb_std", "v_alb_dlx", "v_lgt", "v_card"], rnd.randint(1, 3))
    ORDERS.append((f"o{n}", "approved_import", rnd.choice(["completed", "completed", "processing", "cancelled"]),
                   rnd.random() < 0.4, "pickup" if rnd.random() < 0.4 else "delivery",
                   rnd.choice(["gcash", "maya", "bank_transfer"]),
                   f"2026-12-{rnd.randint(1, 9):02d} {rnd.randint(0, 23):02d}:{rnd.randint(0, 59):02d}:00",
                   rnd.choice([0, 0, 1, 333, 1999]), 0, [(v, rnd.randint(1, 4)) for v in vs], {"bulk": True}))

def order_sql(o):
    key, origin, ful, walk_in, method, pay, placed, disc, ship, lines, extra = o
    lines = [(v, qn) for v, qn in lines if qn > 0]
    if method == "pickup": ship = 0
    gross = sum(VARIANTS[v][3] * qn for v, qn in lines)
    sub = extra.get("subtotal", gross)
    disc = min(disc, sub)
    cust = "null" if walk_in else f"'{U('cust1')}'"
    zone = "null" if method == "pickup" else f"'{U('zone1')}'"
    s = (f"insert into public.orders (id, reference, customer_id, branch_id, walk_in, method, fulfillment, payment,"
         f" contact_snapshot, destination_snapshot, shipping_zone_id, shipping_rule_version, placed_at,"
         f" subtotal_centavos, discount_centavos, shipping_centavos, report_origin) values ('{U(key)}', 'KPH-T-{key}',"
         f" {cust}, '{U('br_BCD')}', {str(walk_in).lower()}, '{method}', '{ful}', 'unpaid',"
         f" '{{\"name\":\"Fictional Person\",\"email\":\"fictional.person@example.test\",\"phone\":\"09170000000\"}}',"
         f" '{{\"street\":\"1 Fictional St\",\"city\":\"Bacolod\",\"province\":\"Negros Occidental\"}}', {zone}, 1,"
         f" '{placed}+08', {sub}, {disc}, {ship}, {'null' if origin is None else repr(origin)});\n")
    for v, qn in lines:
        s += (f"insert into public.order_items (order_id, variant_id, name_snapshot, sku_snapshot, variant_snapshot,"
              f" quantity, unit_price_centavos) values ('{U(key)}', '{U(v)}', 'snap', '{VARIANTS[v][2]}', 'snap',"
              f" {qn}, {VARIANTS[v][3]});\n")
    s += (f"insert into public.payments (order_id, method, expected_centavos) values ('{U(key)}', '{pay}',"
          f" {sub - disc + ship});\n")
    if extra.get("internal_demo"):
        s += f"insert into kph_private.internal_demo_orders (id) values ('{U(key)}');\n"
    return s

CATALOG_SQL = "".join([
    "".join(f"insert into public.branches (id, code, name, delivery_priority, active) values ('{U('br_'+c)}', '{c}', '{n} (test)', {i+1}, true);\n"
            for i, (c, n) in enumerate(BR)),
    f"insert into public.categories (id, slug, name, display_only) values ('{U('albums')}', 'albums-t', 'Albums', false), ('{U('merch')}', 'merch-t', 'Merchandise', false);\n",
    f"insert into public.artists (id, name) values ('{U('a1')}', 'Fictional Group One'), ('{U('a2')}', 'Fictional Group Two');\n",
    "".join(f"insert into public.products (id, slug, name, category_id, artist_id, description, featured, published, report_origin) values ('{U(k)}', '{k}', '{n}', '{U(c)}', {('null' if a is None else repr(U(a)))}, '', false, true, '{o}');\n"
            for k, (n, c, a, o) in PRODUCTS.items()),
    "".join(f"insert into public.product_variants (id, product_id, sku, label, price_centavos, is_default, sellable, report_origin) values ('{U(k)}', '{U(p)}', '{sku}', '{lab}', {pr}, {str(d).lower()}, true, '{o}');\n"
            for k, (p, lab, sku, pr, d, o) in VARIANTS.items()),
    f"insert into kph_private.internal_demo_products (id) values ('{U('p_demo')}');\n",
    "insert into public.business_settings (singleton, low_stock_threshold) values (true, 4) on conflict do nothing;\n",
    "insert into public.shipping_rules (version, shipping_centavos, free_threshold_centavos, cod_max_centavos, active) values (1, 18000, 250000, 1000000, true);\n",
    f"insert into public.shipping_zones (id, code, name, enabled, cod_enabled) values ('{U('zone1')}', 'Z1', 'Zone (test)', true, true);\n",
    f"insert into public.customers (id, display_name, email, phone) values ('{U('cust1')}', 'Fictional Person', 'fictional.person@example.test', '09170000000');\n",
])
INV = {("BCD", "v_alb_std"): (10, 2), ("TAL", "v_alb_std"): (5, 0), ("SIL", "v_alb_std"): (0, 0),
       ("BCD", "v_lgt"): (3, 1), ("SIL", "v_lgt"): (1, 0), ("TAL", "v_devonly"): (7, 0), ("BCD", "v_devref"): (2, 0),
       ("BCD", "v_card"): (50, 5)}
INV_SQL = "".join(f"insert into public.inventory (branch_id, variant_id, on_hand, reserved) values ('{U('br_'+b)}', '{U(v)}', {oh}, {rs});\n"
                  for (b, v), (oh, rs) in INV.items())
